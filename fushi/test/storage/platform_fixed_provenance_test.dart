import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/browser_extension_installer.dart';
import 'package:fushi/src/media/import/archive_password_prompt.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import 'package:fushi/src/storage/data_root_provenance.dart';
import 'package:fushi/src/storage/platform_fixed_restore.dart';
import 'package:fushi/src/storage/secure_storage_file.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// BUG-6372：平台固定项只从本机用过的数据根移回；密码「忘掉」时旧文件里的也要忘掉。

const String _secrets = 'flutter_secure_storage.dat';
const String _prefs = 'shared_preferences.json';

/// 陌生目录里别人的东西：私钥、扩展代码、DLL、密码存储、图标。
const Map<String, String> _foreign = <String, String>{
  'browser_extension_crx.key': 'old-key-old-key-old-key-old-key-',
  'fushi-browser-extension/background.js': 'evil()',
  'fushi-browser-extension.crx': 'evil',
  'voice_hook_runtime/v1/hook.dll': 'evil',
  'updates/setup.exe': 'evil',
  'ankimobile_imported_expressions.json': '[1]',
};

final class _EmptyVault implements ArchivePasswordVault {
  @override
  Future<void> delete(String key) async {}
  @override
  Future<int> deleteWithPrefix(String prefix) async => 0;
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
}

void main() {
  final TestDefaultBinaryMessenger messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const MethodChannel pathProvider = MethodChannel(
    'plugins.flutter.io/path_provider',
  );
  File at(Directory root, String rel) =>
      File(p.joinAll(<String>[root.path, ...rel.split('/')]));

  late Directory tmp;
  late Directory platform;
  late Directory defaultDocs;
  late DataRootMigrationTarget picked;
  late Directory pickedSupport;
  String? dataRoot;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_provenance_');
    platform = Directory(p.join(tmp.path, 'platform'));
    at(platform, _prefs)
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    defaultDocs = Directory(p.join(tmp.path, 'Docs', 'data'))
      ..createSync(recursive: true);
    picked = DataRootMigrationTarget.customRoot(p.join(tmp.path, 'picked'));
    pickedSupport = picked.supportRoot..createSync(recursive: true);
    dataRoot = null;
    SharedPreferences.setMockInitialValues(<String, Object>{});
    AppPaths.debugDataRootReader = () async => dataRoot;
    messenger.setMockMethodCallHandler(
      pathProvider,
      (MethodCall call) async => platform.path,
    );
  });
  tearDown(() {
    AppPaths.debugDataRootReader = null;
    messenger.setMockMethodCallHandler(pathProvider, null);
    tmp.deleteSync(recursive: true);
  });

  void writeAll(Directory root, Map<String, String> files) => files.forEach(
    (String rel, String text) => at(root, rel)
      ..createSync(recursive: true)
      ..writeAsStringSync(text),
  );
  Map<String, String> snapshot(Directory root) => <String, String>{
    for (final FileSystemEntity e in root.listSync(recursive: true))
      if (e is File && p.basename(e.path) != _prefs)
        p.posix.joinAll(p.split(p.relative(e.path, from: root.path))): e
            .readAsStringSync(),
  };

  Future<List<String>> migrate(
    (Directory, Directory) from,
    DataRootMigrationTarget target, {
    bool failCommit = false,
  }) async {
    final List<String> left = <String>[];
    await const DataRootMigrator().migrate(
      DataRootMigrationRequest(
        oldDocumentsRoot: from.$1,
        oldSupportRoot: from.$2,
        platformSupportRoot: platform,
        provenance: await DataRootProvenance.load(),
        target: target,
        documentsTopLevelIncludeNames: null,
        onPlatformFixedLeft: (List<String> paths) async => left.addAll(paths),
        commitLocation: (DataRootMigrationTarget t) async {
          if (failCommit) throw const FileSystemException('injected');
          dataRoot = t.dataRootPrefValue;
        },
      ),
    );
    return left;
  }

  DataRootMigrationTarget home() => DataRootMigrationTarget.defaultLocation(
    pickedPath: defaultDocs.path,
    defaultDocumentsRoot: defaultDocs.path,
    platformSupportRoot: platform.path,
  );

  test('选中的目录里本来就有平台固定项：只列出，迁入、重启、再迁出都不导入', () async {
    writeAll(pickedSupport, _foreign);
    writeAll(platform, <String, String>{'fushi.db': 'db'});
    final List<String> left = await migrate((defaultDocs, platform), picked);
    expect(left, hasLength(_foreign.length));
    expect(snapshot(platform), isEmpty);

    // 现在它是当前数据根了，启动时照样不导入。
    await restorePlatformFixedEntriesAtStartup();
    expect(snapshot(platform), isEmpty);
    expect(platform.listSync().single.path, at(platform, _prefs).path);

    await migrate((picked.documentsRoot, pickedSupport), home());
    expect(snapshot(platform), <String, String>{'fushi.db': 'db'});
    expect(snapshot(pickedSupport), _foreign);
  });

  test('提交失败整次回滚，陌生目录之后仍不可信', () async {
    writeAll(pickedSupport, _foreign);
    writeAll(platform, <String, String>{'fushi.db': 'db'});
    await expectLater(
      migrate((defaultDocs, platform), picked, failCommit: true),
      throwsA(isA<DataRootMigrationException>()),
    );
    dataRoot = p.dirname(pickedSupport.path);
    await restorePlatformFixedEntriesAtStartup();
    expect(snapshot(platform), <String, String>{'fushi.db': 'db'});
  });

  test('升级前就在用的数据根：记成用过的；迁走再迁回，那里的还能移回', () async {
    dataRoot = p.dirname(pickedSupport.path);
    writeAll(pickedSupport, <String, String>{'fushi.db': 'db'});
    await restorePlatformFixedEntriesAtStartup();
    final DataRootProvenance provenance = await DataRootProvenance.load();
    expect(provenance.isUsed(pickedSupport.path), isTrue);

    picked.documentsRoot.createSync();
    await migrate((picked.documentsRoot, pickedSupport), home());
    writeAll(pickedSupport, _foreign);
    final List<String> left = await migrate((defaultDocs, platform), picked);
    expect(
      at(platform, 'browser_extension_crx.key').readAsStringSync(),
      _foreign['browser_extension_crx.key'],
    );
    expect(snapshot(platform).values, isNot(contains('evil')));
    expect(left, contains(p.join(pickedSupport.path, 'voice_hook_runtime')));
  });

  test('误搬走的扩展不搬回代码，启动刷新从内置资产重建，.crx 由旧钥重签', () async {
    dataRoot = p.dirname(pickedSupport.path);
    writeAll(pickedSupport, _foreign);
    await restorePlatformFixedEntriesAtStartup();
    await refreshBundledBrowserExtensionIfStale(
      serverConfig: const BrowserExtensionServerConfig(
        host: '127.0.0.1',
        port: 19633,
        token: 't',
      ),
    );
    final Directory copy = Directory(
      p.join(platform.path, 'fushi-browser-extension'),
    );
    expect(at(copy, 'manifest.json').existsSync(), isTrue);
    expect(
      await installedBrowserExtensionBuild(copy),
      await bundledBrowserExtensionFingerprint(),
    );
    expect(
      at(platform, 'fushi-browser-extension.crx').lengthSync(),
      greaterThan(1000),
    );
    expect(
      at(platform, 'browser_extension_crx.key').readAsStringSync(),
      _foreign['browser_extension_crx.key'],
    );
  });

  test('忘记全部密码：没合并回来的旧文件一并清掉，解不开的说出位置', () async {
    const WindowsSecureStorageFile codec = WindowsSecureStorageFile();
    const String key = '${AppArchivePasswordProvider.storageKeyPrefix}x';
    void seal(File file, Map<String, String> entries) => file
      ..createSync(recursive: true)
      ..writeAsBytesSync(codec.encode(entries));
    final DataRootProvenance provenance = await DataRootProvenance.load();
    final Directory earlier = Directory(p.join(tmp.path, 'earlier', 'support'));
    await provenance.recordUsed(earlier.path);
    await provenance.adopt(pickedSupport.path);
    seal(at(earlier, _secrets), <String, String>{key: 'pw'});
    final File mixed = at(pickedSupport, _secrets);
    seal(mixed, <String, String>{key: 'pw', 'other': 'keep'});
    final File live = at(platform, _secrets);
    seal(live, <String, String>{'b': '2'});
    final File unreadable = at(platform, '$_secrets.0123456789abcdef')
      ..writeAsStringSync('sealed by someone else');

    final ({int cleared, List<String> kept}) result =
        await forgetAllArchivePasswords(vault: _EmptyVault());
    expect(result.cleared, 2);
    expect(result.kept, <String>[unreadable.path]);
    expect(at(earlier, _secrets).existsSync(), isFalse);
    expect(codec.decode(mixed.readAsBytesSync()), <String, String>{
      'other': 'keep',
    });
    expect(codec.decode(live.readAsBytesSync()), <String, String>{'b': '2'});
    expect(unreadable.existsSync(), isTrue);

    // 重启后也不会从旧文件里复活。
    dataRoot = p.dirname(earlier.path);
    await restorePlatformFixedEntriesAtStartup();
    expect(codec.decode(live.readAsBytesSync()), <String, String>{'b': '2'});
  }, skip: Platform.isWindows ? false : '只有 Windows 有这个文件');
}
