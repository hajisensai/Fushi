// BUG-6040：v183 宿主步骤 `n1/legacy_plans_final`（abortStartup）开头解析旧下载计划的
// 后端。没配外接后端（qB 地址空 / 没选下载设备；iOS 没有内置引擎、默认就解析到 qB）时
// 身份构造抛 VideoDownloadBackendUnavailable，而解析只接了旧的 ArgumentError——异常漏出
// 步骤、整个初始化失败，Windows / iOS 更新后白屏。没配后端必须解析成「后端不可用」，
// 旧计划照样导入、标 needsAttention。
import 'dart:io';

import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/media/downloads/download_preferences.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';

import '../helpers/test_platform_services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_legacy_backend_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<LegacyDownloadBackend> resolve(QbConnectionConfig config) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    await prefs.setQbConnectionConfig(config);
    final AppModel app = AppModel(testPlatformServices())
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: tmp)
      ..wireDatabaseForTesting(db);
    return app.downloadCenter.full.legacyDownloadBackend(db);
  }

  test('选了 qBittorrent 但没填地址：解析成后端不可用，不抛', () async {
    expect(
      await resolve(
        const QbConnectionConfig(
          backend: QbConnectionConfig.backendQbittorrent,
        ),
      ),
      isA<LegacyUnavailableDownloadBackend>(),
    );
  });

  test('qB 地址没写 scheme（用户现场 127.0.0.1:7474）：解析成后端不可用，不抛', () async {
    expect(
      await resolve(
        const QbConnectionConfig(
          backend: QbConnectionConfig.backendQbittorrent,
          baseUrl: '127.0.0.1:7474',
        ),
      ),
      isA<LegacyUnavailableDownloadBackend>(),
    );
  });

  test('选了下载设备但没选哪台：解析成后端不可用，不抛', () async {
    expect(
      await resolve(
        const QbConnectionConfig(backend: QbConnectionConfig.backendFushiHost),
      ),
      isA<LegacyUnavailableDownloadBackend>(),
    );
  });

  test('qBittorrent 填了地址：仍解析成外接后端', () async {
    final LegacyDownloadBackend backend = await resolve(
      const QbConnectionConfig(
        backend: QbConnectionConfig.backendQbittorrent,
        baseUrl: 'http://127.0.0.1:8080',
      ),
    );
    expect(backend, isA<LegacyExternalDownloadBackend>());
    expect(
      (backend as LegacyExternalDownloadBackend).identity.kind,
      QbConnectionConfig.backendQbittorrent,
    );
  });
}
