import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/discovery/media_discovery_service.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/media/discovery/opds_server_config.dart';
import 'package:fushi/src/media/discovery/user_servers/opds_discovery_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../../helpers/test_platform_services.dart';

/// 发现源注册表建在已装载的偏好上（用户自配源与 BT 站都来自偏好）。
///
/// 以前偏好没装载时先建一份缺用户源的注册表、装载后第一次取用再换掉；现在偏好只在初始化
/// 完成后的界面里读，没装载就取 = 读偏好直接抛（单一判据，见 `AppModel.prefsRepo`），
/// 装载后第一次取用就是完整的注册表、之后命中缓存。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('偏好没装载就取注册表直接抛，不先给一份缺用户源的', () {
    final AppModel appModel = AppModel(testPlatformServices());
    expect(() => appModel.prefsRepo, throwsStateError);
    expect(
      () => appModel.discoveryHost.mediaDiscoveryService,
      throwsStateError,
    );
  });

  test('装载后第一次取用就带用户自配的 OPDS 源，之后命中缓存', () async {
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory dir = Directory.systemTemp.createTempSync(
      'discovery_prefs_gate',
    );
    final AppModel appModel = AppModel(testPlatformServices());
    await prefs.setDiscoveryOpdsServers(<OpdsServerConfig>[
      OpdsServerConfig(
        id: 'lib1',
        name: 'Library',
        catalogUrl: Uri.parse('https://books.example.com/api/v1/opds'),
      ),
    ]);
    appModel.wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);

    final MediaDiscoveryService service =
        appModel.discoveryHost.mediaDiscoveryService;
    expect(
      service.sources.whereType<OpdsDiscoverySource>().map(
        (MediaDiscoverySource s) => s.id,
      ),
      <String>[opdsSourceIdFor('lib1')],
    );
    expect(
      identical(appModel.discoveryHost.mediaDiscoveryService, service),
      isTrue,
    );

    prefs.dispose();
    await db.close();
    dir.deleteSync(recursive: true);
  });
}
