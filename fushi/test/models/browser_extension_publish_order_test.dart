import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/browser_extension_installer.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/browser_extension_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/test_platform_services.dart';

class _TestAppModel extends AppModel {
  _TestAppModel() : super(testPlatformServices());
}

/// BUG-6330：下发给扩展的指纹（`extensionBuild`）只在磁盘副本就位之后才变成新版；
/// 刷新失败时下发磁盘上真实的那一版。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel paths = MethodChannel('plugins.flutter.io/path_provider');
  const String oldBuild = '0123456789abcdef';
  late Directory copy;
  late BrowserExtensionHost host;
  late String bundled;

  setUp(() async {
    final Directory root = Directory.systemTemp.createTempSync('fushi_pub_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (MethodCall _) async => root.path);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(paths, null);
      await db.close();
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final AppModel app = _TestAppModel()
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: root)
      ..wireDatabaseForTesting(db);
    host = app.browserExtensionHost;
    bundled = await bundledBrowserExtensionFingerprint();
    copy = Directory(
      AppStorageArea.browserExtension.pathUnder(
        (await browserExtensionSupportRoot()).path,
      ),
    );
    if (copy.existsSync()) copy.deleteSync(recursive: true);
    addTearDown(() {
      if (copy.existsSync()) copy.deleteSync(recursive: true);
    });
  });

  File inCopy(String name) => File(p.join(copy.path, name));

  void seedOldCopy() {
    inCopy('content.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('// old');
    inCopy('fushi-defaults.js').writeAsStringSync(
      buildBrowserExtensionDefaultsJs(
        const BrowserExtensionServerConfig(
          host: '127.0.0.1',
          port: 1,
          token: 't',
        ),
        build: oldBuild,
      ),
    );
  }

  test('the new build is published only once it is on disk', () async {
    seedOldCopy();
    bool finished = false;
    final Future<void> refresh = host
        .refreshBrowserExtensionCopy()
        .whenComplete(() => finished = true);
    int observed = 0;
    while (!finished) {
      if (host.browserExtensionPublishedBuild == bundled) {
        expect(await installedBrowserExtensionBuild(copy), bundled);
      }
      observed++;
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    await refresh;
    expect(observed, greaterThan(1));
    expect(host.browserExtensionPublishedBuild, bundled);
    expect(await installedBrowserExtensionBuild(copy), bundled);
  });

  test('a failed refresh publishes what is really on disk, and preparing the '
      'extension afterwards publishes the new build', () async {
    seedOldCopy();
    // manifest.json 的位置被非空目录占着，换不上去。
    File(p.join(copy.path, 'manifest.json', 'x')).createSync(recursive: true);
    await expectLater(
      host.refreshBrowserExtensionCopy(),
      throwsA(isA<FileSystemException>()),
    );
    expect(host.browserExtensionBuild, bundled);
    expect(host.browserExtensionPublishedBuild, oldBuild);
    expect(inCopy('content.js').readAsStringSync(), '// old');

    Directory(p.join(copy.path, 'manifest.json')).deleteSync(recursive: true);
    await host.prepareBrowserExtensionCopy(
      serverConfig: const BrowserExtensionServerConfig(
        host: '127.0.0.1',
        port: 2,
        token: 'u',
      ),
    );
    expect(host.browserExtensionPublishedBuild, bundled);
    expect(inCopy('content.js').readAsStringSync(), isNot('// old'));
  });

  test('nothing installed: refresh writes nothing', () async {
    await host.refreshBrowserExtensionCopy();
    expect(copy.existsSync(), isFalse);
    expect(host.browserExtensionPublishedBuild, bundled);
  });
}
