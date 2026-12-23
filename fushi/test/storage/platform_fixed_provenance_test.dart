import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/browser_extension_crx.dart';
import 'package:fushi/src/lookup/browser_extension_installer.dart';
import 'package:fushi/src/media/import/archive_password_prompt.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import 'package:fushi/src/storage/data_root_provenance.dart';
import 'package:fushi/src/storage/platform_fixed_restore.dart';
import 'package:fushi/src/storage/secure_storage_file.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart';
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
  late SharedPreferences prefs;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('fushi_provenance_');
    platform = Directory(p.join(tmp.path, 'platform'));
    at(platform, _prefs)
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    defaultDocs = Directory(p.join(tmp.path, 'Docs', 'data'))
      ..createSync(recursive: true);
    picked = DataRootMigrationTarget.customRoot(p.join(tmp.path, 'picked'));
    pickedSupport = Directory(p.join(tmp.path, 'picked', 'support'))
      ..createSync(recursive: true);
    expect(pickedSupport.path, picked.supportRoot.path);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    prefs = await SharedPreferences.getInstance();
    messenger.setMockMethodCallHandler(
      pathProvider,
      (MethodCall call) async => platform.path,
    );
  });
  tearDown(() {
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

  Future<void> setDataRoot(String? root) async => root == null
      ? await prefs.remove(AppPaths.dataRootPrefKey)
      : await prefs.setString(AppPaths.dataRootPrefKey, root);

  /// 旧版已经在用 [support] 所在的数据根，现在升级、启动。
  Future<void> upgradeOn(Directory support) async {
    await setDataRoot(p.dirname(support.path));
    await restorePlatformFixedEntriesAtStartup();
  }

  /// 启动后平台目录里有没有陌生目录的东西。
  Future<void> expectNothingImported() async {
    await restorePlatformFixedEntriesAtStartup();
    expect(snapshot(platform), isEmpty);
  }

  const String marker = 'data_root_identity';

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
          await setDataRoot(t.dataRootPrefValue);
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
    await setDataRoot(p.dirname(pickedSupport.path));
    await restorePlatformFixedEntriesAtStartup();
    expect(snapshot(platform), <String, String>{'fushi.db': 'db'});
  });

  test('升级步骤只认当时正在用的那个；做过之后再出现的没登记的数据根不认', () async {
    writeAll(pickedSupport, _foreign);
    await upgradeOn(pickedSupport);
    expect(
      at(platform, 'browser_extension_crx.key').readAsStringSync(),
      _foreign['browser_extension_crx.key'],
    );

    at(platform, 'browser_extension_crx.key').deleteSync();
    at(platform, 'ankimobile_imported_expressions.json').deleteSync();
    at(platform, 'fushi-browser-extension.crx').deleteSync();
    final Directory other = Directory(p.join(tmp.path, 'other', 'support'));
    writeAll(other, _foreign);
    await setDataRoot(p.dirname(other.path));
    await expectNothingImported();
  });

  test('全新安装升级步骤先跑完，安装器随后选的陌生目录不会被认成用过', () async {
    await restorePlatformFixedEntriesAtStartup();
    await setDataRoot(p.dirname(pickedSupport.path));
    writeAll(pickedSupport, _foreign);
    await expectNothingImported();
  });

  test('先登记成未核实的目录，升级步骤不改口', () async {
    await (await DataRootProvenance.load()).adopt(pickedSupport.path);
    writeAll(pickedSupport, _foreign);
    await setDataRoot(p.dirname(pickedSupport.path));
    await expectNothingImported();
  });

  test('升级时盘没接上：留到接上那次再登记，其间换选的目录不算', () async {
    final Directory late = Directory(p.join(tmp.path, 'usb', 'support'));
    await upgradeOn(late);
    writeAll(late, _foreign);
    await restorePlatformFixedEntriesAtStartup();
    expect(at(platform, 'browser_extension_crx.key').existsSync(), isTrue);
  });

  group('绑定目录身份，不只是路径', () {
    setUp(() async {
      writeAll(pickedSupport, <String, String>{'fushi.db': 'db'});
      await upgradeOn(pickedSupport);
      expect(at(pickedSupport, marker).existsSync(), isTrue);
    });

    test('同一路径换了内容：没有标记或标记不对都不认，换回来又认', () async {
      final String id = at(pickedSupport, marker).readAsStringSync();
      at(pickedSupport, marker).deleteSync();
      writeAll(pickedSupport, _foreign);
      await expectNothingImported();
      at(pickedSupport, marker).writeAsStringSync('0' * 32);
      await expectNothingImported();
      at(pickedSupport, marker).writeAsStringSync(id);
      await restorePlatformFixedEntriesAtStartup();
      expect(at(platform, 'browser_extension_crx.key').existsSync(), isTrue);
    });

    test('标记连同目录被拷到别处：那里的路径没登记，不认', () async {
      final Directory copy = Directory(p.join(tmp.path, 'copy', 'support'));
      writeAll(copy, <String, String>{
        ..._foreign,
        marker: at(pickedSupport, marker).readAsStringSync(),
      });
      await setDataRoot(p.dirname(copy.path));
      await expectNothingImported();
    });

    test('解析出的位置与偏好里写的不是同一个目录：不认', () async {
      await setDataRoot(p.join(tmp.path, 'elsewhere'));
      final result = await (await DataRootProvenance.load()).confirm(
        support: pickedSupport,
        platform: platform,
        isCurrent: true,
      );
      expect(result, (root: null, undecided: false));
    });

    test('标记不随数据根搬走；迁走、处理完后撤销登记，再选它只列出', () async {
      picked.documentsRoot.createSync();
      final DataRootMigrationTarget next = DataRootMigrationTarget.customRoot(
        p.join(tmp.path, 'next'),
      );
      await migrate((picked.documentsRoot, pickedSupport), next);
      expect(at(next.supportRoot, marker).existsSync(), isFalse);
      expect(at(next.supportRoot, 'fushi.db').existsSync(), isTrue);
      expect(at(pickedSupport, marker).existsSync(), isFalse);
      expect((await DataRootProvenance.load()).knownSupportRoots, <String>[
        next.supportRoot.path,
      ]);

      writeAll(pickedSupport, _foreign);
      final List<String> left = await migrate((
        next.documentsRoot,
        next.supportRoot,
      ), picked);
      expect(left, hasLength(_foreign.length));
      await expectNothingImported();
    });

    test('只剩标记的目录，迁移预检与引擎校验都不当成已有数据', () async {
      final DataRootMigrationTarget next = DataRootMigrationTarget.customRoot(
        p.join(tmp.path, 'next'),
      );
      writeAll(next.supportRoot, <String, String>{marker: 'stale'});
      expect(dataRootSupportHasData(next.supportRoot.path), isFalse);
      picked.documentsRoot.createSync();
      await migrate((picked.documentsRoot, pickedSupport), next);
      expect(at(next.supportRoot, 'fushi.db').existsSync(), isTrue);
    });
  });

  test('解析出的旧根与登记的未核实路径写法不同（链接指过去的）：迁走时照样不导入', () async {
    writeAll(pickedSupport, <String, String>{..._foreign, 'fushi.db': 'db'});
    picked.documentsRoot.createSync();
    await (await DataRootProvenance.load()).adopt(pickedSupport.path);
    await setDataRoot(p.dirname(pickedSupport.path));
    final String alias = p.join(tmp.path, 'alias');
    if (Platform.isWindows) {
      final ProcessResult made = Process.runSync('cmd', <String>[
        '/c',
        'mklink',
        '/J',
        alias,
        p.dirname(pickedSupport.path),
      ]);
      expect(made.exitCode, 0);
    } else {
      Link(alias).createSync(p.dirname(pickedSupport.path));
    }
    final List<String> left = await migrate((
      Directory(p.join(alias, 'documents')),
      Directory(p.join(alias, 'support')),
    ), home());
    expect(snapshot(platform), <String, String>{'fushi.db': 'db'});
    expect(left, hasLength(_foreign.length));
  });

  test('误搬走的扩展不搬回代码，启动刷新从内置资产重建，.crx 由旧钥重签', () async {
    writeAll(pickedSupport, _foreign);
    await upgradeOn(pickedSupport);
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

  group('签名私钥这次没处理成', () {
    const String keyName = 'browser_extension_crx.key';
    const BrowserExtensionServerConfig config = BrowserExtensionServerConfig(
      host: '127.0.0.1',
      port: 19633,
      token: 't',
    );
    Directory copy() =>
        Directory(p.join(platform.path, 'fushi-browser-extension'));
    File crx() => at(platform, 'fushi-browser-extension.crx');
    void expectOldKeyInUse() =>
        expect(at(platform, keyName).readAsStringSync(), _foreign[keyName]);

    /// 占住数据根里的旧钥匙，改名会报 32（正被使用）。
    Future<void> whileKeyIsHeld(Future<void> Function() body) async {
      final RandomAccessFile held = await at(pickedSupport, keyName).open();
      try {
        await body();
      } finally {
        await held.close();
      }
    }

    test('不安排扩展重建，刷新也不生成新钥匙；下次启动旧钥归位', () async {
      writeAll(pickedSupport, _foreign);
      await whileKeyIsHeld(() async {
        await upgradeOn(pickedSupport);
        expect(extensionSigningKeyPending, isTrue);
        expect(copy().existsSync(), isFalse);
        expect(crx().existsSync(), isFalse);
        await refreshBundledBrowserExtensionIfStale(serverConfig: config);
        expect(at(platform, keyName).existsSync(), isFalse);
      });
      await restorePlatformFixedEntriesAtStartup();
      expect(extensionSigningKeyPending, isFalse);
      await refreshBundledBrowserExtensionIfStale(serverConfig: config);
      expectOldKeyInUse();
      expect(crx().lengthSync(), greaterThan(1000));
    });

    test('平台目录那把是坏的、已经挪开，旧钥却没归位：同样不生成', () async {
      writeAll(pickedSupport, _foreign);
      writeAll(platform, <String, String>{keyName: 'half'});
      await whileKeyIsHeld(() async {
        await upgradeOn(pickedSupport);
        expect(copy().existsSync(), isFalse);
      });
      await restorePlatformFixedEntriesAtStartup();
      expectOldKeyInUse();
    });

    test('平台目录已有扩展与 .crx：副本照常更新，.crx 等旧钥归位后补打', () async {
      writeAll(pickedSupport, _foreign);
      writeAll(platform, <String, String>{
        'fushi-browser-extension/manifest.json': 'stale',
        'fushi-browser-extension.crx': 'signed before',
      });
      await whileKeyIsHeld(() async {
        await upgradeOn(pickedSupport);
        await refreshBundledBrowserExtensionIfStale(serverConfig: config);
        expect(at(platform, keyName).existsSync(), isFalse);
        expect(crx().readAsStringSync(), 'signed before');
        await expectLater(
          prepareBundledBrowserExtension(serverConfig: config),
          throwsA(isA<BrowserExtensionSigningKeyPending>()),
        );
      });
      // 文件时间的精度可能只有 2 秒（FAT）。
      crx().setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 1)),
      );
      await restorePlatformFixedEntriesAtStartup();
      await refreshBundledBrowserExtensionIfStale(serverConfig: config);
      expectOldKeyInUse();
      expect(crx().lengthSync(), greaterThan(1000));
    });

    test('迁走那次没移成：旧根留着登记，之后启动再试，成了才撤销', () async {
      writeAll(pickedSupport, <String, String>{'fushi.db': 'db'});
      picked.documentsRoot.createSync();
      await upgradeOn(pickedSupport);
      writeAll(pickedSupport, <String, String>{keyName: _foreign[keyName]!});
      await whileKeyIsHeld(() async {
        await migrate((picked.documentsRoot, pickedSupport), home());
        await restorePlatformFixedEntriesAtStartup();
        expect(extensionSigningKeyPending, isTrue);
      });
      await restorePlatformFixedEntriesAtStartup();
      expect(extensionSigningKeyPending, isFalse);
      expectOldKeyInUse();
      expect((await DataRootProvenance.load()).knownSupportRoots, isEmpty);
    });
  }, skip: Platform.isWindows ? false : '靠 Windows 的打开独占造失败');

  test('标记这次写不成：不登记、不算做完，下次再来；其间新选的目录仍不认', () async {
    writeAll(pickedSupport, _foreign);
    // 标记的位置被一个目录占着：写不进去。
    final Directory blocker = Directory(p.join(pickedSupport.path, marker))
      ..createSync();
    await upgradeOn(pickedSupport);
    expect(prefs.getBool(DataRootProvenance.legacyRegisteredPrefKey), isNull);
    expect((await DataRootProvenance.load()).knownSupportRoots, isEmpty);
    expect(snapshot(platform), isEmpty);
    expect(extensionSigningKeyPending, isTrue);

    final Directory other = Directory(p.join(tmp.path, 'other', 'support'));
    writeAll(other, _foreign);
    final DataRootProvenance provenance = await DataRootProvenance.load();
    final Map<String, Object> before = <String, Object>{
      for (final String k in prefs.getKeys()) k: prefs.get(k)!,
    };
    await provenance.adopt(other.path);
    await setDataRoot(p.dirname(other.path));
    await expectNothingImported();
    expect(prefs.getBool(DataRootProvenance.legacyRegisteredPrefKey), isTrue);

    // 没换目录、标记写得进去了：补上。
    SharedPreferences.setMockInitialValues(before);
    prefs = await SharedPreferences.getInstance();
    blocker.deleteSync();
    await restorePlatformFixedEntriesAtStartup();
    expect(at(platform, 'browser_extension_crx.key').existsSync(), isTrue);
  });

  test('用户自己删掉平台目录里的扩展：不会每次启动又建回来', () async {
    writeAll(pickedSupport, _foreign);
    await upgradeOn(pickedSupport);
    final Directory copy = Directory(
      p.join(platform.path, 'fushi-browser-extension'),
    );
    expect(copy.existsSync(), isTrue);
    copy.deleteSync(recursive: true);
    at(platform, 'fushi-browser-extension.crx').deleteSync();
    await restorePlatformFixedEntriesAtStartup();
    expect(copy.existsSync(), isFalse);
    expect(at(platform, 'fushi-browser-extension.crx').existsSync(), isFalse);
  });

  test('忘记全部密码：恢复途中被杀留下的暂存文件也清掉，清不掉就说出来', () async {
    final Directory staging = Directory(
      p.join(platform.path, 'platform_fixed_restore'),
    );
    writeAll(staging, <String, String>{_secrets: 'half written'});
    final RandomAccessFile held = await at(staging, _secrets).open();
    ({int cleared, List<String> kept}) result;
    try {
      result = await forgetAllArchivePasswords(vault: _EmptyVault());
      if (Platform.isWindows) {
        expect(result.kept, <String>[at(staging, _secrets).path]);
      }
    } finally {
      await held.close();
    }
    result = await forgetAllArchivePasswords(vault: _EmptyVault());
    expect(result.kept, isEmpty);
    expect(staging.existsSync(), isFalse);
  });

  test('忘记全部密码：没合并回来的旧文件一并清掉，解不开的说出位置', () async {
    const WindowsSecureStorageFile codec = WindowsSecureStorageFile();
    const String key = '${AppArchivePasswordProvider.storageKeyPrefix}x';
    void seal(File file, Map<String, String> entries) => file
      ..createSync(recursive: true)
      ..writeAsBytesSync(codec.encode(entries));
    final DataRootProvenance provenance = await DataRootProvenance.load();
    final Directory earlier = Directory(p.join(tmp.path, 'earlier', 'support'));
    seal(at(earlier, _secrets), <String, String>{key: 'pw'});
    await provenance.adopt(earlier.path);
    await provenance.adopt(pickedSupport.path);
    // 确认没有：上一级列得出来，里面没有它。
    Directory(p.join(tmp.path, 'emptied')).createSync();
    await provenance.adopt(p.join(tmp.path, 'emptied', 'support'));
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
  }, skip: Platform.isWindows ? false : '只有 Windows 有这个文件');

  test('忘记全部密码时移动盘没插：说出那个位置；插回来也不复活，之后新存的不受影响', () async {
    const WindowsSecureStorageFile codec = WindowsSecureStorageFile();
    const String prefix = archivePasswordKeyPrefix;
    final Directory root = Directory(p.join(tmp.path, 'usb'));
    final Directory usb = Directory(p.join(root.path, 'support'));
    writeAll(usb, <String, String>{'fushi.db': 'db'});
    await upgradeOn(usb);
    at(
      usb,
      _secrets,
    ).writeAsBytesSync(codec.encode(<String, String>{'${prefix}old': 'pw'}));
    final Directory away = root.renameSync(p.join(tmp.path, 'unplugged'));

    final ({int cleared, List<String> kept}) result =
        await forgetAllArchivePasswords(vault: _EmptyVault());
    expect(result.cleared, 0);
    expect(result.kept, <String>[at(usb, _secrets).path]);

    away.renameSync(root.path);
    final File live = at(platform, _secrets)
      ..writeAsBytesSync(
        codec.encode(<String, String>{'${prefix}new': 'saved later'}),
      );
    await restorePlatformFixedEntriesAtStartup();
    expect(codec.decode(live.readAsBytesSync()), <String, String>{
      '${prefix}new': 'saved later',
    });
    expect(at(usb, _secrets).existsSync(), isFalse);
  }, skip: Platform.isWindows ? false : '只有 Windows 有这个文件');
}
