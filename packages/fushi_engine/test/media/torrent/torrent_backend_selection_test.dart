import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_client.dart';
import 'package:fushi_engine/media/torrent/qb_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/routed_torrent_backend.dart';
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

  group('classifyTorrentBackendClaim', () {
    const TorrentBackendClaimVerdict ok = TorrentBackendClaimVerdict.claimable;
    const TorrentBackendClaimVerdict embeddedDown =
        TorrentBackendClaimVerdict.embeddedUnavailable;
    const TorrentBackendClaimVerdict unconfigured =
        TorrentBackendClaimVerdict.unconfigured;

    test('auto：已有任务留在自己的后端上，不随落点翻转', () {
      final QbConnectionConfig auto = _config(
        QbConnectionConfig.backendAuto,
        baseUrl: 'http://nas:8080',
      );
      // 内置变可用后新任务落到内置，运行库缺失时建的 qB 任务仍认领到 qB。
      expect(resolveTorrentBackendForPlacement(auto, _ready), _embedded);
      expect(classifyTorrentBackendClaim(auto, _ready, _qb), ok);
      expect(classifyTorrentBackendClaim(auto, _ready, _embedded), ok);
      // 运行库缺失：内置任务认领不到、要用户处理（不悄悄交给 qB）。
      expect(
        classifyTorrentBackendClaim(auto, _dllMissing, _embedded),
        embeddedDown,
      );
      expect(classifyTorrentBackendClaim(auto, _dllMissing, _qb), ok);
      expect(
        classifyTorrentBackendClaim(auto, _dllMissing, _host),
        unconfigured,
      );
    });

    test('显式后端：只认它；qB 没配好也认领不到；配置换掉了内置引擎不算运行库不可用', () {
      expect(
        classifyTorrentBackendClaim(
          _config(_embedded, baseUrl: 'http://nas:8080'),
          _ready,
          _qb,
        ),
        unconfigured,
      );
      expect(
        classifyTorrentBackendClaim(
          _config(_qb, baseUrl: 'http://nas:8080'),
          _dllMissing,
          _embedded,
        ),
        unconfigured,
      );
      expect(
        classifyTorrentBackendClaim(_config(_qb), _ready, _qb),
        unconfigured,
      );
      expect(
        classifyTorrentBackendClaim(_config(_embedded), _dllMissing, _embedded),
        embeddedDown,
      );
      expect(
        classifyTorrentBackendClaim(
          _config(_host, remoteHostUrl: 'http://peer:8766'),
          _ready,
          _host,
        ),
        ok,
      );
    });

    test('无内置引擎的平台：auto 与显式内置都规约成 qB，内置任务算配置容不下', () {
      expect(
        classifyTorrentBackendClaim(
          _config(_embedded, baseUrl: 'http://nas:8080'),
          _ios,
          _qb,
        ),
        ok,
      );
      expect(
        classifyTorrentBackendClaim(
          _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
          _ios,
          _embedded,
        ),
        unconfigured,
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
      // 列不出来按契约抛，不折叠成「确实没有」。
      await expectLater(
        backend.listTorrents(),
        throwsA(isA<TorrentBackendUnreachable>()),
      );
      await expectLater(
        backend.listFiles('0123456789abcdef0123456789abcdef01234567'),
        throwsA(isA<TorrentBackendUnreachable>()),
        reason: '答不上来不是「种子里没文件」',
      );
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

    test('claim：认领得到时配置定成任务所在的那个后端；认领不到的两种原因由引擎分好', () {
      final TorrentBackendClaim claimed = dllMissing.claim(
        _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
        _qb,
      );
      expect(claimed, isA<TorrentBackendClaimed>());
      final TorrentBackendPlacement placement =
          (claimed as TorrentBackendClaimed).placement;
      expect(placement.backend, _qb);
      expect(placement.config.backend, _qb);
      expect(
        dllMissing.claim(
          _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
          _embedded,
        ),
        isA<TorrentBackendClaimEmbeddedUnavailable>(),
      );
      expect(
        dllMissing.claim(_config(_qb, baseUrl: 'http://nas:8080'), _embedded),
        isA<TorrentBackendClaimUnconfigured>(),
      );
    });

    test('claim：「能不能有内置引擎」读宿主来源的 supported，不由宿主另写', () {
      // 宿主来源说本平台没有内置引擎：内置任务算配置容不下（不是运行库不可用）。
      final TorrentBackendFactory noEmbeddedPlatform = TorrentBackendFactory(
        embedded: const _NoEmbedded(supported: false),
        remote: const UnsupportedRemoteTorrentBackendSource(),
        trackers: TrackerSubscriptionService(
          httpClientFactory: () async => throw UnsupportedError('no network'),
        ),
      );
      expect(
        noEmbeddedPlatform.claim(_config(_embedded), _embedded),
        isA<TorrentBackendClaimUnconfigured>(),
      );
      expect(
        dllMissing.claim(_config(_embedded), _embedded),
        isA<TorrentBackendClaimEmbeddedUnavailable>(),
      );
    });

    test('routed：auto 内置不可用、配了 qB——qB 是落点也是持有者，内置可能有内容就列为够不着', () {
      final RoutedTorrentBackend routed = dllMissing.routed(
        _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
      );
      expect(routed.primaryBackend, _qb);
      expect(routed.holders, <String>[_qb]);
      expect(routed.unreachable, <String>[_embedded]);
      routed.close();

      final TorrentBackendFactory emptyDll = TorrentBackendFactory(
        embedded: const _NoEmbedded(holds: false),
        remote: const UnsupportedRemoteTorrentBackendSource(),
        trackers: TrackerSubscriptionService(
          httpClientFactory: () async => throw UnsupportedError('no network'),
        ),
      );
      final RoutedTorrentBackend clean = emptyDll.routed(
        _config(QbConnectionConfig.backendAuto, baseUrl: 'http://nas:8080'),
      );
      expect(clean.unreachable, isEmpty, reason: '内置引擎一个种子都没有');
      clean.close();
    });

    test('routed：显式 qB——内置引擎不在配置里，不算持有者也不算够不着', () {
      final RoutedTorrentBackend routed = dllMissing.routed(
        _config(_qb, baseUrl: 'http://nas:8080'),
      );
      expect(routed.holders, <String>[_qb]);
      expect(routed.unreachable, isEmpty);
      routed.close();
    });

    test('routed：显式内置不可用——落点如实报不可用，内置列为够不着', () async {
      final RoutedTorrentBackend routed = dllMissing.routed(
        _config(_embedded, baseUrl: 'http://nas:8080'),
      );
      expect(routed.holders, isEmpty);
      expect(routed.unreachable, <String>[_embedded]);
      expect((await routed.probeConnection()).ok, isFalse);
      routed.close();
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
  const _NoEmbedded({this.supported = true, this.holds = true});

  @override
  final bool supported;

  final bool holds;

  @override
  EmbeddedTorrentHostCapabilities? get capabilities => null;

  @override
  Future<EmbeddedTorrentHostClient?> ensure() async => null;

  @override
  bool get holdsTorrents => holds;
}
