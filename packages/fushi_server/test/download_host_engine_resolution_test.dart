// `torrent.engine` 三态 → 新任务落在哪个后端（BUG-5731）：与 app 同一条落点规则
// （引擎 `resolveTorrentBackendForPlacement`）。显式选的后端不可用就是不可用（不起下载后端），
// 不会换成另一个；只有 `auto` 在内置库缺失时退到配好了的 qBittorrent。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_sweep_ledger.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/download_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const EmbeddedTorrentHostCapabilities _kEmbeddedCaps =
    EmbeddedTorrentHostCapabilities(
      libtorrentVersion: 'test',
      supportsLocalPeerRateLimit: true,
      supportsPauseControl: true,
      supportsDetailInfo: true,
      supportsProxy: true,
      supportsProxyMode: true,
      supportsAddDhtNodes: true,
    );

void main() {
  late Directory tmp;
  late FushiDatabase db;
  ServerDownloadHost? host;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_engine_resolution_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await host?.stop();
    host = null;
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<ServerDownloadHost> start({
    required String engine,
    required bool embeddedAvailable,
    String? qbittorrentUrl,
  }) async {
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(torrentEngine: engine, qbittorrentUrl: qbittorrentUrl);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerDownloadHost started = ServerDownloadHost(
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: await ServerIdentity.loadOrCreate(prefs),
      scrape: ServerVideoScrape(
        db: db,
        prefs: prefs,
        config: () => config,
        ledger: VideoScrapeSweepLedger(),
        coordinatorFactory: (scrapeConfig) => VideoSourceScrapeCoordinator(
          database: db,
          config: scrapeConfig,
          registry: VideoMetadataProviderRegistry(
            const <VideoMetadataProvider>[],
          ),
        ),
      ),
      embeddedEngineProbe: () => embeddedAvailable ? _kEmbeddedCaps : null,
    );
    host = started;
    await started.start();
    return started;
  }

  test('显式 embedded + 无内置库 + 配了 qB：不起下载后端，不悄悄落到 qB 上', () async {
    final ServerDownloadHost h = await start(
      engine: ServerConfig.torrentEngineEmbedded,
      embeddedAvailable: false,
      qbittorrentUrl: 'http://127.0.0.1:8080',
    );
    expect(h.resolvedBackend, isNull);
    expect(h.configured, isFalse);
  });

  test('auto + 无内置库 + 配了 qB：退到 qBittorrent', () async {
    final ServerDownloadHost h = await start(
      engine: 'auto',
      embeddedAvailable: false,
      qbittorrentUrl: 'http://127.0.0.1:8080',
    );
    expect(h.resolvedBackend, ServerConfig.torrentEngineQbittorrent);
  });

  test('auto + 内置库可用：内置引擎', () async {
    final ServerDownloadHost h = await start(
      engine: 'auto',
      embeddedAvailable: true,
      qbittorrentUrl: 'http://127.0.0.1:8080',
    );
    expect(h.resolvedBackend, ServerConfig.torrentEngineEmbedded);
  });

  test('显式 qbittorrent 但没配地址：不起下载后端', () async {
    final ServerDownloadHost h = await start(
      engine: ServerConfig.torrentEngineQbittorrent,
      embeddedAvailable: true,
    );
    expect(h.resolvedBackend, isNull);
  });
}
