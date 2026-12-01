import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_client.dart';
import 'package:fushi_engine/media/torrent/qb_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/tracker_subscription.dart';
import 'package:fushi_engine/media/torrent/torrent_backend_selection.dart';
import 'package:test/test.dart';

const String _embedded = QbConnectionConfig.backendEmbedded;
const String _qb = QbConnectionConfig.backendQbittorrent;
const String _host = QbConnectionConfig.backendFushiHost;

const TorrentBackendAvailability _ready = TorrentBackendAvailability(
  embeddedSupported: true,
  embeddedReady: true,
);
const TorrentBackendAvailability _dllMissing = TorrentBackendAvailability(
  embeddedSupported: true,
  embeddedReady: false,
);
const TorrentBackendAvailability _ios = TorrentBackendAvailability(
  embeddedSupported: false,
  embeddedReady: false,
);

QbConnectionConfig _config(
  String backend, {
  String baseUrl = '',
  String remoteHostUrl = '',
}) => QbConnectionConfig(
  backend: backend,
  baseUrl: baseUrl,
  remoteHostUrl: remoteHostUrl,
);

void main() {
  group('resolveTorrentBackendForEnqueue', () {
    test('auto 与显式内置：引擎可用走内置；无内置引擎的平台规约成 qB', () {
      for (final String backend in <String>[
        QbConnectionConfig.backendAuto,
        _embedded,
      ]) {
        expect(
          resolveTorrentBackendForEnqueue(_config(backend), _ready),
          _embedded,
        );
        expect(resolveTorrentBackendForEnqueue(_config(backend), _ios), _qb);
      }
    });

    test('内置引擎此刻不可用：auto 退到 qB，显式选的内置如实报不可用（BUG-5731）', () {
      expect(
        resolveTorrentBackendForEnqueue(
          _config(QbConnectionConfig.backendAuto),
          _dllMissing,
        ),
        _qb,
      );
      expect(
        resolveTorrentBackendForEnqueue(
          _config(_embedded, baseUrl: 'http://nas:8080'),
          _dllMissing,
        ),
        isNull,
        reason: '显式选的后端不可用就是不可用，不悄悄把新任务落到 qB 上',
      );
    });

    test('互联设备：选定了就用它（与本平台能力无关），没选定退到 qB', () {
      expect(
        resolveTorrentBackendForEnqueue(
          _config(_host, remoteHostUrl: 'http://10.0.0.2:8686'),
          _ios,
        ),
        _host,
      );
      expect(resolveTorrentBackendForEnqueue(_config(_host), _ready), _qb);
    });

    test('显式 qB 永远是 qB', () {
      expect(resolveTorrentBackendForEnqueue(_config(_qb), _ready), _qb);
    });
  });

  group('resolveTorrentBackendForPlacement', () {
    test('qB 要有合法地址（与后端身份解析同一判据）', () {
      expect(resolveTorrentBackendForPlacement(_config(_qb), _ready), isNull);
      expect(
        resolveTorrentBackendForPlacement(
          _config(_qb, baseUrl: 'http://127.0.0.1:8080'),
          _ready,
        ),
        _qb,
      );
    });

    test('内置不可用：auto 落到配好了的 qB，显式内置没有落点', () {
      expect(
        resolveTorrentBackendForPlacement(_config(_embedded), _dllMissing),
        isNull,
      );
      expect(
        resolveTorrentBackendForPlacement(
          _config(_embedded, baseUrl: 'http://nas:8080'),
          _dllMissing,
        ),
        isNull,
        reason: '显式内置 + 运行库缺失 + 配了 qB：落点与就绪同一条规则，都是没有',
      );
      expect(
        resolveTorrentBackendForPlacement(
          _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
          _dllMissing,
        ),
        _qb,
      );
      expect(
        resolveTorrentBackendForPlacement(
          _config(QbConnectionConfig.backendAuto),
          _dllMissing,
        ),
        isNull,
      );
      expect(
        resolveTorrentBackendForPlacement(_config(_embedded), _ready),
        _embedded,
      );
    });

    test('互联设备没选定 = 没配好，不悄悄退回本机', () {
      expect(
        resolveTorrentBackendForPlacement(
          _config(_host, baseUrl: 'http://127.0.0.1:8080'),
          _ready,
        ),
        isNull,
        reason: '配了 qB 也不退：用户选的是互联设备',
      );
      expect(resolveTorrentBackendForPlacement(_config(_host), _ready), isNull);
    });
  });

  group('resolveTorrentBackendExact', () {
    test('认领已有任务只认配置解析出的后端，不回退', () {
      expect(
        resolveTorrentBackendExact(
          _config(_embedded, baseUrl: 'http://nas:8080'),
          _dllMissing,
        ),
        isNull,
      );
      expect(resolveTorrentBackendExact(_config(_embedded), _ready), _embedded);
      expect(resolveTorrentBackendExact(_config(_qb), _ready), isNull);
      expect(
        resolveTorrentBackendExact(
          _config(_qb, baseUrl: 'http://nas:8080'),
          _ready,
        ),
        _qb,
      );
      expect(resolveTorrentBackendExact(_config(_host), _ready), isNull);
    });

    test('无内置引擎的平台把 auto 规约成 qB', () {
      expect(
        resolveTorrentBackendExact(
          _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
          _ios,
        ),
        _qb,
      );
    });
  });

  group('resolveTorrentBackendForClaim', () {
    test('auto：已有任务留在自己的后端上，不随落点翻转', () {
      final QbConnectionConfig auto = _config(
        QbConnectionConfig.backendAuto,
        baseUrl: 'http://nas:8080',
      );
      // 内置变可用后新任务落到内置，运行库缺失时建的 qB 任务仍认领到 qB。
      expect(resolveTorrentBackendForPlacement(auto, _ready), _embedded);
      expect(resolveTorrentBackendForClaim(auto, _ready, _qb), _qb);
      expect(resolveTorrentBackendForClaim(auto, _ready, _embedded), _embedded);
      // 运行库缺失：内置任务认领不到（不悄悄交给 qB）。
      expect(
        resolveTorrentBackendForClaim(auto, _dllMissing, _embedded),
        isNull,
      );
      expect(resolveTorrentBackendForClaim(auto, _dllMissing, _qb), _qb);
      expect(resolveTorrentBackendForClaim(auto, _dllMissing, _host), isNull);
    });

    test('显式后端：只认它；qB 没配好也认领不到', () {
      expect(
        resolveTorrentBackendForClaim(
          _config(_embedded, baseUrl: 'http://nas:8080'),
          _ready,
          _qb,
        ),
        isNull,
      );
      expect(
        resolveTorrentBackendForClaim(
          _config(_qb, baseUrl: 'http://nas:8080'),
          _ready,
          _embedded,
        ),
        isNull,
      );
      expect(resolveTorrentBackendForClaim(_config(_qb), _ready, _qb), isNull);
      expect(
        resolveTorrentBackendForClaim(
          _config(_host, remoteHostUrl: 'http://peer:8766'),
          _ready,
          _host,
        ),
        _host,
      );
    });

    test('无内置引擎的平台：auto 与显式内置都规约成 qB', () {
      expect(
        resolveTorrentBackendForClaim(
          _config(_embedded, baseUrl: 'http://nas:8080'),
          _ios,
          _qb,
        ),
        _qb,
      );
      expect(
        resolveTorrentBackendForClaim(
          _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
          _ios,
          _embedded,
        ),
        isNull,
      );
    });
  });

  group('TorrentBackendFactory', () {
    final TorrentBackendFactory dllMissing = TorrentBackendFactory(
      embedded: const _NoEmbedded(),
      remote: const UnsupportedRemoteTorrentBackendSource(),
      trackers: TrackerSubscriptionService(
        httpClientFactory: () async => throw UnsupportedError('no network'),
      ),
    );

    test('显式内置不可用：给如实报不可用的后端，不悄悄改问 qB', () async {
      final TorrentBackend backend = dllMissing.forEnqueue(
        _config(_embedded, baseUrl: 'http://nas:8080'),
      );
      expect(backend, isA<UnavailableTorrentBackend>());
      final TorrentProbeOutcome probe = await backend.probeConnection();
      expect(probe.ok, isFalse);
      expect(await backend.listTorrents(), isEmpty);
      backend.close();
    });

    test('auto 内置不可用：退到 qB', () {
      final TorrentBackend backend = dllMissing.forEnqueue(
        _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
      );
      expect(backend, isA<QbTorrentBackend>());
      backend.close();
    });

    test('placement：auto 内置不可用时定成 qB，配置与构造都是那个具体后端', () {
      final TorrentBackendPlacement? placed = dllMissing.placement(
        _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
      );
      expect(placed, isNotNull);
      expect(placed!.backend, _qb);
      expect(placed.config.backend, _qb, reason: '`auto` 不原样流到下游');
      expect(placed.config.baseUrl, 'http://nas:8080');
      final TorrentBackend backend = placed.open();
      expect(backend, isA<QbTorrentBackend>());
      backend.close();
    });

    test('placement：显式内置不可用 / qB 没配地址 → 没有落点', () {
      expect(
        dllMissing.placement(_config(_embedded, baseUrl: 'http://nas:8080')),
        isNull,
      );
      expect(
        dllMissing.placement(_config(QbConnectionConfig.backendAuto)),
        isNull,
      );
    });

    test('claim：配置定成任务所在的那个后端', () {
      final TorrentBackendPlacement? claimed = dllMissing.claim(
        _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
        _qb,
      );
      expect(claimed?.backend, _qb);
      expect(claimed?.config.backend, _qb);
      expect(
        dllMissing.claim(
          _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
          _embedded,
        ),
        isNull,
      );
    });

    test('exactTraits：选择与能力读同一份快照', () {
      expect(dllMissing.exactTraits(_config(_embedded)), isNull);
      expect(dllMissing.exactTraits(_config(_qb, baseUrl: 'http://nas:8080')), (
        backend: _qb,
        capabilities: TorrentBackendCapabilities.all,
      ));
    });
  });
}

/// 本平台有内置引擎、但此刻建不出来（运行库缺失）。
final class _NoEmbedded implements EmbeddedTorrentBackendSource {
  const _NoEmbedded();

  @override
  bool get supported => true;

  @override
  EmbeddedTorrentHostCapabilities? get capabilities => null;

  @override
  Future<EmbeddedTorrentHostClient?> ensure() async => null;
}
