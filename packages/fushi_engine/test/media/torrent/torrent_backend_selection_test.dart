import 'package:fushi_engine/media/torrent/anime_download_config.dart';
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
    test('auto 与显式内置：引擎可用走内置，不可用退到 qB', () {
      for (final String backend in <String>[
        QbConnectionConfig.backendAuto,
        _embedded,
      ]) {
        expect(
          resolveTorrentBackendForEnqueue(_config(backend), _ready),
          _embedded,
        );
        expect(
          resolveTorrentBackendForEnqueue(_config(backend), _dllMissing),
          _qb,
        );
        expect(resolveTorrentBackendForEnqueue(_config(backend), _ios), _qb);
      }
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

  group('readyTorrentBackend', () {
    test('qB 要有合法地址（与后端身份解析同一判据）', () {
      expect(readyTorrentBackend(_config(_qb), _ready), isNull);
      expect(
        readyTorrentBackend(
          _config(_qb, baseUrl: 'http://127.0.0.1:8080'),
          _ready,
        ),
        _qb,
      );
    });

    test('内置不可用且没配 qB → 没有就绪的后端', () {
      expect(readyTorrentBackend(_config(_embedded), _dllMissing), isNull);
      expect(
        readyTorrentBackend(
          _config(_embedded, baseUrl: 'http://nas:8080'),
          _dllMissing,
        ),
        _qb,
      );
      expect(readyTorrentBackend(_config(_embedded), _ready), _embedded);
    });

    test('互联设备没选定 = 没配好，不悄悄退回本机', () {
      expect(
        readyTorrentBackend(
          _config(_host, baseUrl: 'http://127.0.0.1:8080'),
          _ready,
        ),
        isNull,
        reason: '配了 qB 也不退：用户选的是互联设备',
      );
      expect(readyTorrentBackend(_config(_host), _ready), isNull);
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
}
