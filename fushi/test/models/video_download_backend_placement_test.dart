// BUG-5731 复审：app 的「本机当前后端」只有一份解析结果。新任务落点身份、就绪判据、
// 管线认领任务时取后端都从同一个落点（`TorrentBackendFactory.placement`）派生。
//
// 回归场景：`auto` + 内置引擎不可用（运行库缺失 / 下载服务还没备好路径）+ 配了 qB。落点
// 规则让 `auto` 退到 qB，就绪判据放行、任务按 qB 身份落库；取后端若另走「连 auto 也不回退」
// 的 exact 规则，就拿到 null，任务刚建就卡在「原后端没配置」。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/downloads/video_download_pipeline_runtime.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart'
    show EmbeddedTorrentHostCapabilities;
import 'package:fushi_engine/media/torrent/qb_torrent_backend.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';

import '../helpers/test_platform_services.dart';

/// 本平台有内置引擎，但此刻运行库加载不了。
class _EmbeddedMissingAppModel extends AppModel {
  _EmbeddedMissingAppModel() : super(testPlatformServices());

  @override
  bool get supportsEmbeddedTorrent => true;

  @override
  EmbeddedTorrentHostCapabilities? probeEmbeddedTorrentCapabilities() => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_download_placement_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<_EmbeddedMissingAppModel> appWith(QbConnectionConfig config) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    await prefs.setQbConnectionConfig(config);
    return _EmbeddedMissingAppModel()
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: tmp)
      ..wireDatabaseForTesting(db);
  }

  test('auto + 内置不可用 + 配了 qB：就绪、落点与管线取后端是同一个 qB', () async {
    final _EmbeddedMissingAppModel app = await appWith(
      const QbConnectionConfig(
        backend: QbConnectionConfig.backendAuto,
        baseUrl: 'http://127.0.0.1:8080',
      ),
    );

    expect(
      app.readyVideoDownloadBackend,
      QbConnectionConfig.backendQbittorrent,
    );
    final VideoDownloadBackendTarget target = await app
        .currentVideoDownloadBackendTarget();
    expect(target.identity.kind, QbConnectionConfig.backendQbittorrent);

    final VideoDownloadBackendCache cache = VideoDownloadBackendCache();
    addTearDown(cache.close);
    final VideoDownloadBackendBinding? binding = await app
        .resolveVideoDownloadBackendForTesting(target.identity.kind, cache);
    expect(binding, isNotNull, reason: '按 qB 身份落库的任务必须取得到 qB 后端');
    expect(binding!.backend, isA<QbTorrentBackend>());
    expect(binding.identity.kind, target.identity.kind);
    expect(binding.identity.profileId, target.identity.profileId);
    expect(binding.identity.fingerprint, target.identity.fingerprint);

    // 运行库缺失时落在内置引擎上的旧任务：如实报运行库不可用，不认领到 qB 上。
    await expectLater(
      app.resolveVideoDownloadBackendForTesting(
        QbConnectionConfig.backendEmbedded,
        cache,
      ),
      throwsA(
        isA<VideoDownloadPipelineActionRequired>().having(
          (VideoDownloadPipelineActionRequired e) => e.message,
          'message',
          videoDownloadEmbeddedBackendUnavailableMessage,
        ),
      ),
    );
  });

  test('配置已换成别的后端：落在旧后端上的任务取不到后端（管线报原后端没配置）', () async {
    final _EmbeddedMissingAppModel app = await appWith(
      const QbConnectionConfig(
        backend: QbConnectionConfig.backendQbittorrent,
        baseUrl: 'http://127.0.0.1:8080',
      ),
    );
    final VideoDownloadBackendCache cache = VideoDownloadBackendCache();
    addTearDown(cache.close);
    expect(
      await app.resolveVideoDownloadBackendForTesting(
        QbConnectionConfig.backendEmbedded,
        cache,
      ),
      isNull,
    );
  });

  test('显式内置 + 内置不可用：三处一致地报不可用，不悄悄落到 qB', () async {
    final _EmbeddedMissingAppModel app = await appWith(
      const QbConnectionConfig(
        backend: QbConnectionConfig.backendEmbedded,
        baseUrl: 'http://127.0.0.1:8080',
      ),
    );

    expect(app.readyVideoDownloadBackend, isNull);
    await expectLater(
      app.currentVideoDownloadBackendTarget(),
      throwsA(isA<VideoDownloadBackendUnavailable>()),
    );
    final VideoDownloadBackendCache cache = VideoDownloadBackendCache();
    addTearDown(cache.close);
    await expectLater(
      app.resolveVideoDownloadBackendForTesting(
        QbConnectionConfig.backendEmbedded,
        cache,
      ),
      throwsA(isA<VideoDownloadPipelineActionRequired>()),
    );
  });
}
