/// 下载后端的**选择规则**与**构造工厂**：app 与 fushi_server 共用这一处。
///
/// 以前「该用哪个后端」在 app 写了五份（`_torrentBackendFor` 静默退到 qB、
/// `_createExactTorrentBackend` 返回 null、就绪判据 `readyVideoDownloadBackend`、
/// 可借出判据、新任务落点身份 `_currentVideoDownloadBackendIdentity`），服务端又写一份
/// （`_resolveEngine`），构造 qB 客户端时服务端还漏挂 tracker 订阅。现在规则只有下面三个
/// 纯函数，构造只有 [TorrentBackendFactory]：
///
/// - [resolveTorrentBackendForEnqueue]：投递新任务 / 打开任务面板时问哪个后端。**显式
///   选的后端就是它**：显式选了内置引擎而它此刻不可用（DLL 缺失、下载服务还没备好路径）
///   → null（不可用，不悄悄换到 qB 上）；只有 `auto` 在内置引擎不可用时退到外接 qB。
///   选中互联设备却没选定设备 → 外接 qB（qB 的探测会如实报「没配置」）。
/// - [resolveTorrentBackendForPlacement]：新任务**落在**哪个后端——上面那个后端真的配好了
///   （qB 要有合法地址、互联设备要已选定）才算；没配好 → null。新任务落点身份、就绪判据、
///   能力位、服务端启动解析都只看它（BUG-5731：落点与就绪以前各按一条规则算，选内置但
///   运行库缺失、配了 qB 时一个放行一个抛错）。
/// - [resolveTorrentBackendExact]：借给已配对设备的后端只认配置解析出的那一个，连 `auto`
///   也不回退（对端问的是「这台设备选的引擎」，不借一台它没选的）。
///
/// - [classifyTorrentBackendClaim]：认领**已有**任务——任务落在哪个后端就问那个后端，
///   只要配置还容得下它（选的就是它；`auto` 能落到的内置引擎与外接 qB 都算）、它此刻可用
///   且配好了。`auto` 的新任务落点会随内置引擎可用性在两者间翻转，已有任务不跟着翻。
///   认领不到时分两种：配置容得下、但内置引擎此刻不可用（宿主报「运行库不可用」，要用户
///   处理）与配置已容不下 / 没配好（宿主报「原后端没配置」）——这条分类只在这里算一次，
///   宿主只把 [TorrentBackendClaim] 映射成自己的报错。
/// - 对**已有内容**做操作（任务面板、种子详情、改名 / 移动、整理文件名）问
///   [TorrentBackendFactory.routed]：配置容得下的全部后端合成一个视图，列表合并、按种子
///   所在的后端分派（`routed_torrent_backend.dart`）。
///
/// 本机「当前后端」只有一份解析结果：[TorrentBackendFactory.placement]。它按落点规则定出
/// 具体后端、把配置定成这个具体后端（`auto` 不原样流到下游），并按同一份能力快照构造
/// 后端；app 的新任务落点身份、就绪判据、旧任务迁移都从这一个值派生（BUG-5731 复审：
/// 落点按落点规则、取后端按 exact 规则时，`auto` + 内置不可用 + 配了 qB 会让任务按 qB
/// 身份落库、管线却取不到后端而卡死）。管线取后端走 [TorrentBackendFactory.claim]，与
/// 落点同一套「配置定成具体后端 + 同一份能力快照构造」；是不是同一台后端由管线的身份
/// 指纹比对，不靠取后端时拒绝回退。
///
/// 与设计系统无关的纯 Dart 层（引擎包，不依赖 Flutter）。
library;

import 'package:fushi_core/fushi_core.dart' show InvariantError;
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_client.dart';
import 'package:fushi_engine/media/torrent/qb_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/qbittorrent_client.dart';
import 'package:fushi_engine/media/torrent/routed_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/tracker_subscription.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart'
    show
        normalizeQbBackendAddress,
        videoDownloadEmbeddedBackendUnavailableMessage;

/// 选择后端时的本机能力快照。
final class TorrentBackendAvailability {
  const TorrentBackendAvailability({
    required this.embeddedSupported,
    required this.embeddedReady,
  });

  /// 本平台具备内置引擎（桌面 + Android + 服务端；iOS 没有）。
  final bool embeddedSupported;

  /// 内置引擎此刻能接任务（运行库可加载、落盘路径已备好，或会话已经开着）。
  final bool embeddedReady;
}

/// 投递新任务问哪个后端（`embedded` / `qbittorrent` / `fushi_host`），见库注释；null =
/// 显式选的内置引擎此刻不可用。
String? resolveTorrentBackendForEnqueue(
  QbConnectionConfig config,
  TorrentBackendAvailability availability,
) {
  final String kind = config.resolveBackend(
    embeddedSupported: availability.embeddedSupported,
  );
  if (kind == QbConnectionConfig.backendEmbedded &&
      !availability.embeddedReady) {
    // 显式选的就是它：不可用如实报不可用。`auto` 才按「有内置用内置、否则外接」退。
    return config.backend == QbConnectionConfig.backendAuto
        ? QbConnectionConfig.backendQbittorrent
        : null;
  }
  if (kind == QbConnectionConfig.backendFushiHost && !config.isConfigured) {
    return QbConnectionConfig.backendQbittorrent;
  }
  return kind;
}

/// [kind] 在 [config] 下是否配好了：内置引擎恒为真（可用性由
/// [TorrentBackendAvailability] 管），互联设备要已选定，qB 要有合法地址
/// （[normalizeQbBackendAddress]：要求 http/https scheme + 非空 host，与后端身份
/// 解析同一判据——两套一松一严时会放行一个随后解析身份就抛错的配置）。
bool torrentBackendConfigured(String kind, QbConnectionConfig config) =>
    switch (kind) {
      QbConnectionConfig.backendEmbedded => true,
      QbConnectionConfig.backendFushiHost => config.isConfigured,
      _ => normalizeQbBackendAddress(config.baseUrl).isNotEmpty,
    };

/// 新任务落在哪个后端；null = 本机没配好任何能接任务的后端（就绪判据就是它的非空）。
///
/// 选了互联设备就只认它：没选定设备 = 没配好，不悄悄退回本机后端（构造时的
/// [resolveTorrentBackendForEnqueue] 会退到 qB，那只是为了让面板有个如实报
/// 「没配置」的后端可问）。
String? resolveTorrentBackendForPlacement(
  QbConnectionConfig config,
  TorrentBackendAvailability availability,
) {
  if (config.backend == QbConnectionConfig.backendFushiHost) {
    return config.isConfigured ? QbConnectionConfig.backendFushiHost : null;
  }
  final String? kind = resolveTorrentBackendForEnqueue(config, availability);
  return kind != null && torrentBackendConfigured(kind, config) ? kind : null;
}

/// 借给已配对设备的后端：配置解析出的那一个，没配好 / 内置引擎不可用 → null，
/// 不回退。
String? resolveTorrentBackendExact(
  QbConnectionConfig config,
  TorrentBackendAvailability availability,
) {
  final String kind = config.resolveBackend(
    embeddedSupported: availability.embeddedSupported,
  );
  if (kind == QbConnectionConfig.backendEmbedded &&
      !availability.embeddedReady) {
    return null;
  }
  return torrentBackendConfigured(kind, config) ? kind : null;
}

/// 配置容不容得下 [kind]：配置解析出的就是它，或 `auto` 下的外接 qB（`auto` 在内置
/// 引擎不可用时会落到 qB）。不看可用性与配没配好。
bool torrentBackendAdmits(
  QbConnectionConfig config,
  String kind, {
  required bool embeddedSupported,
}) {
  if (kind == config.resolveBackend(embeddedSupported: embeddedSupported)) {
    return true;
  }
  return config.backend == QbConnectionConfig.backendAuto &&
      kind == QbConnectionConfig.backendQbittorrent;
}

/// 具体后端名的全集（`auto` 不在其中）。
const List<String> kTorrentBackendKinds = <String>[
  QbConnectionConfig.backendEmbedded,
  QbConnectionConfig.backendQbittorrent,
  QbConnectionConfig.backendFushiHost,
];

/// 认领落在某个后端上的已有任务的判定（[classifyTorrentBackendClaim]）。
enum TorrentBackendClaimVerdict {
  /// 配置容得下它、此刻可用、配好了。
  claimable,

  /// 落在内置引擎上、配置仍容得下它，但内置引擎此刻不可用（运行库缺失 / 下载服务还没
  /// 备好路径）：要用户处理，不交给别的后端。
  embeddedUnavailable,

  /// 配置已容不下它（换成了别的后端），或它没配好（qB 没有合法地址、互联设备没选定）。
  unconfigured,
}

/// 已有任务落在 [kind] 上时认不认领得到：配置容得下它（[torrentBackendAdmits]）、此刻
/// 可用（内置引擎要 embeddedReady）且配好了（[torrentBackendConfigured]）才
/// [TorrentBackendClaimVerdict.claimable]；认领不到的两种原因见枚举。
TorrentBackendClaimVerdict classifyTorrentBackendClaim(
  QbConnectionConfig config,
  TorrentBackendAvailability availability,
  String kind,
) {
  if (!torrentBackendAdmits(
    config,
    kind,
    embeddedSupported: availability.embeddedSupported,
  )) {
    return TorrentBackendClaimVerdict.unconfigured;
  }
  if (kind == QbConnectionConfig.backendEmbedded &&
      !availability.embeddedReady) {
    return TorrentBackendClaimVerdict.embeddedUnavailable;
  }
  return torrentBackendConfigured(kind, config)
      ? TorrentBackendClaimVerdict.claimable
      : TorrentBackendClaimVerdict.unconfigured;
}

/// 宿主的内置引擎来源（app：懒建 + 数据根迁移门；服务端：按 `torrent.library`
/// 探测）。
abstract interface class EmbeddedTorrentBackendSource {
  /// 本平台具备内置引擎。
  bool get supported;

  /// 内置宿主此刻**能**建出来时同步给出 DLL 能力（不建 session、不起 isolate）；
  /// 建不出来 → null。
  EmbeddedTorrentHostCapabilities? get capabilities;

  /// 要真会话时才建（幂等、并发去重）；建不出来 → null。
  Future<EmbeddedTorrentHostClient?> ensure();

  /// 内置引擎里**可能**有种子：会话开着、fast-resume 目录里有种子，或说不清（落盘路径
  /// 还没备好）。为 false 时它一个种子都没有，[TorrentBackendFactory.routed] 不为列个表
  /// 去建会话（BUG-1053），也不把它算成「可能有内容却够不着」。
  bool get holdsTorrents;
}

/// 宿主借已配对设备 BT 引擎（`fushi_host`）的来源。没有这种能力的宿主（无头服务端
/// 不借别人的引擎）用 [UnsupportedRemoteTorrentBackendSource]。
abstract interface class RemoteTorrentBackendSource {
  /// 按已选定设备的 [config] 建后端；[trackers] 由工厂统一传入。
  TorrentBackend open(
    QbConnectionConfig config,
    TrackerSubscriptionService trackers,
  );
}

/// 不借远程引擎的宿主：配置里也不可能选到 `fushi_host`，被问到就是装配错误。
final class UnsupportedRemoteTorrentBackendSource
    implements RemoteTorrentBackendSource {
  const UnsupportedRemoteTorrentBackendSource();

  @override
  TorrentBackend open(
    QbConnectionConfig config,
    TrackerSubscriptionService trackers,
  ) => throw InvariantError('this host cannot borrow a remote torrent engine');
}

/// 唯一的后端构造工厂：三种后端都挂同一份 tracker 订阅。
final class TorrentBackendFactory {
  TorrentBackendFactory({
    required this.embedded,
    required this.remote,
    required this.trackers,
  });

  final EmbeddedTorrentBackendSource embedded;
  final RemoteTorrentBackendSource remote;
  final TrackerSubscriptionService trackers;

  /// 此刻的本机能力快照（内置引擎能力只读一次，选择与构造用同一份）。
  TorrentBackendAvailability get availability =>
      _availability(embedded.supported ? embedded.capabilities : null);

  TorrentBackendAvailability _availability(
    EmbeddedTorrentHostCapabilities? capabilities,
  ) => TorrentBackendAvailability(
    embeddedSupported: embedded.supported,
    embeddedReady: capabilities != null,
  );

  /// 投递新任务、探测连接用的后端（[resolveTorrentBackendForEnqueue]）；对已有内容做
  /// 操作用 [routed]。
  /// 恒有返回：没配好的 qB 也照建，它的探测与操作会如实报「没配置」；显式选的内置引擎
  /// 不可用时给 [UnavailableTorrentBackend]（探测如实报不可用，不悄悄改问 qB）。调用方
  /// 用完 `close()`（内置引擎的视图 close 不连累常驻会话）。
  TorrentBackend forEnqueue(QbConnectionConfig config) {
    final EmbeddedTorrentHostCapabilities? capabilities = embedded.supported
        ? embedded.capabilities
        : null;
    final String? kind = resolveTorrentBackendForEnqueue(
      config,
      _availability(capabilities),
    );
    if (kind == null) {
      return const UnavailableTorrentBackend(
        videoDownloadEmbeddedBackendUnavailableMessage,
      );
    }
    return _build(kind, config, capabilities);
  }

  /// 本机当前的落点后端（[resolveTorrentBackendForPlacement]）；没配好任何能接任务的
  /// 后端 → null。返回值里的配置已定成具体后端，建身份、算缓存键、构造后端都用它，
  /// 构造读的是与选择同一份能力快照。
  TorrentBackendPlacement? placement(QbConnectionConfig config) {
    final EmbeddedTorrentHostCapabilities? capabilities = embedded.supported
        ? embedded.capabilities
        : null;
    return _placed(
      resolveTorrentBackendForPlacement(config, _availability(capabilities)),
      config,
      capabilities,
    );
  }

  /// 配置容得下的具体后端（[torrentBackendAdmits]，按宿主来源的 `supported`）：已有任务
  /// 可能落在其中任何一台上；不在其中的后端的连接可以关掉。
  Set<String> admittedKinds(QbConnectionConfig config) => <String>{
    for (final String kind in kTorrentBackendKinds)
      if (torrentBackendAdmits(
        config,
        kind,
        embeddedSupported: embedded.supported,
      ))
        kind,
  };

  /// 认领落在 [kind] 上的已有任务（[classifyTorrentBackendClaim]，分类只在这里算一次，
  /// 用与构造同一份能力快照）。认领得到时给出的落点形状与 [placement] 相同（配置定成
  /// [kind]、同一份能力快照构造）；宿主只把另外两种结果映射成自己的报错。
  TorrentBackendClaim claim(QbConnectionConfig config, String kind) {
    final EmbeddedTorrentHostCapabilities? capabilities = embedded.supported
        ? embedded.capabilities
        : null;
    return switch (classifyTorrentBackendClaim(
      config,
      _availability(capabilities),
      kind,
    )) {
      TorrentBackendClaimVerdict.claimable => TorrentBackendClaimed(
        _pin(kind, config, capabilities),
      ),
      TorrentBackendClaimVerdict.embeddedUnavailable =>
        const TorrentBackendClaimEmbeddedUnavailable(),
      TorrentBackendClaimVerdict.unconfigured =>
        const TorrentBackendClaimUnconfigured(),
    };
  }

  /// 对**已有内容**做操作用的后端视图（[RoutedTorrentBackend]）：落点那一台按
  /// [forEnqueue] 的规则定（投递 / 探测 / 能力位问它，用到时才建），配置容得下、此刻
  /// 认领得到的每一台都算持有者（内置引擎一个种子都没有时除外，见
  /// [EmbeddedTorrentBackendSource.holdsTorrents]），列表合并、按种子所在的后端分派；
  /// 配置容得下、可能有内容却此刻不可用的列进 [RoutedTorrentBackend.unreachable]。
  /// 全部按同一份能力快照选择与构造。调用方用完 `close()`。
  RoutedTorrentBackend routed(QbConnectionConfig config) {
    final EmbeddedTorrentHostCapabilities? capabilities = embedded.supported
        ? embedded.capabilities
        : null;
    final TorrentBackendAvailability availability = _availability(capabilities);
    final String? enqueueKind = resolveTorrentBackendForEnqueue(
      config,
      availability,
    );
    final bool embeddedHolds = embedded.supported && embedded.holdsTorrents;
    final List<RoutedTorrentBackendMember> holders =
        <RoutedTorrentBackendMember>[];
    final List<String> unreachable = <String>[];
    for (final String kind in <String>[
      ?enqueueKind,
      ...kTorrentBackendKinds.where((String k) => k != enqueueKind),
    ]) {
      final bool mayHold =
          kind != QbConnectionConfig.backendEmbedded || embeddedHolds;
      switch (classifyTorrentBackendClaim(config, availability, kind)) {
        case TorrentBackendClaimVerdict.claimable:
          if (!mayHold) continue;
          final TorrentBackendPlacement pinned = _pin(
            kind,
            config,
            capabilities,
          );
          holders.add(RoutedTorrentBackendMember(kind, pinned.open));
        case TorrentBackendClaimVerdict.embeddedUnavailable:
          if (mayHold) unreachable.add(kind);
        case TorrentBackendClaimVerdict.unconfigured:
          break;
      }
    }
    return RoutedTorrentBackend(
      primary: enqueueKind == null
          ? RoutedTorrentBackendMember(
              QbConnectionConfig.backendEmbedded,
              () => const UnavailableTorrentBackend(
                videoDownloadEmbeddedBackendUnavailableMessage,
              ),
            )
          : RoutedTorrentBackendMember(
              enqueueKind,
              () => _build(enqueueKind, config, capabilities),
            ),
      holders: holders,
      unreachable: unreachable,
    );
  }

  TorrentBackendPlacement? _placed(
    String? kind,
    QbConnectionConfig config,
    EmbeddedTorrentHostCapabilities? capabilities,
  ) => kind == null ? null : _pin(kind, config, capabilities);

  /// 把 [config] 定成具体后端 [kind]，并按同一份能力快照构造。
  TorrentBackendPlacement _pin(
    String kind,
    QbConnectionConfig config,
    EmbeddedTorrentHostCapabilities? capabilities,
  ) {
    final QbConnectionConfig pinned = config.copyWith(backend: kind);
    return TorrentBackendPlacement._(
      backend: kind,
      config: pinned,
      open: () => _build(kind, pinned, capabilities),
    );
  }

  /// 可借给已配对设备的那个后端（[resolveTorrentBackendExact]）此刻的能力：内置引擎读
  /// DLL 能力位（不建会话、不起 isolate），外接 qB 能力齐全；没有可借的 → null。选择与
  /// 能力读同一份快照。
  ({String backend, TorrentBackendCapabilities capabilities})? exactTraits(
    QbConnectionConfig config,
  ) {
    final EmbeddedTorrentHostCapabilities? capabilities = embedded.supported
        ? embedded.capabilities
        : null;
    final String? kind = resolveTorrentBackendExact(
      config,
      _availability(capabilities),
    );
    return switch (kind) {
      null => null,
      QbConnectionConfig.backendEmbedded => (
        backend: kind,
        capabilities: capabilities!.backendCapabilities,
      ),
      _ => (backend: kind, capabilities: TorrentBackendCapabilities.all),
    };
  }

  /// 可借给已配对设备的后端（[resolveTorrentBackendExact]）；没有 → null。本机自己的
  /// 任务取后端走 [placement]。
  TorrentBackend? exact(QbConnectionConfig config) {
    final EmbeddedTorrentHostCapabilities? capabilities = embedded.supported
        ? embedded.capabilities
        : null;
    final String? kind = resolveTorrentBackendExact(
      config,
      _availability(capabilities),
    );
    return kind == null ? null : _build(kind, config, capabilities);
  }

  TorrentBackend _build(
    String kind,
    QbConnectionConfig config,
    EmbeddedTorrentHostCapabilities? capabilities,
  ) {
    switch (kind) {
      case QbConnectionConfig.backendEmbedded:
        // 选择时已确认 capabilities 非空（embeddedReady）。
        return EmbeddedTorrentBackendProxy(
          host: embedded.ensure(),
          capabilities: capabilities!,
          trackerSubscriptionService: trackers,
          autoAddTrackerSubscription: config.autoAddTrackerSubscription,
          trackerSubscriptionUrl: config.trackerSubscriptionUrl,
        );
      case QbConnectionConfig.backendFushiHost:
        return remote.open(config, trackers);
      default:
        return QbTorrentBackend(
          QBittorrentClient(
            baseUrl: config.baseUrl,
            username: config.username,
            password: config.password,
          ),
          trackerSubscriptionService: trackers,
          autoAddTrackerSubscription: config.autoAddTrackerSubscription,
          trackerSubscriptionUrl: config.trackerSubscriptionUrl,
        );
    }
  }
}

/// 认领已有任务的结果（[TorrentBackendFactory.claim]）。
sealed class TorrentBackendClaim {
  const TorrentBackendClaim();
}

/// 认领得到：[placement] 是定成任务所在后端的落点。
final class TorrentBackendClaimed extends TorrentBackendClaim {
  const TorrentBackendClaimed(this.placement);

  final TorrentBackendPlacement placement;
}

/// 任务落在内置引擎上、配置仍容得下它，但内置引擎此刻不可用（宿主报「运行库不可用」，
/// 要用户处理）。
final class TorrentBackendClaimEmbeddedUnavailable extends TorrentBackendClaim {
  const TorrentBackendClaimEmbeddedUnavailable();
}

/// 配置已容不下任务所在的后端（换了后端），或它没配好（宿主报「原后端没配置」）。
final class TorrentBackendClaimUnconfigured extends TorrentBackendClaim {
  const TorrentBackendClaimUnconfigured();
}

/// 定成具体后端的一次解析结果（[TorrentBackendFactory.placement] /
/// [TorrentBackendFactory.claim]）。
final class TorrentBackendPlacement {
  const TorrentBackendPlacement._({
    required this.backend,
    required this.config,
    required TorrentBackend Function() open,
  }) : _open = open;

  /// 具体后端名（`embedded` / `qbittorrent` / `fushi_host`，不会是 `auto`）。
  final String backend;

  /// 定成 [backend] 的配置（`backend` 字段已是具体后端）。
  final QbConnectionConfig config;

  final TorrentBackend Function() _open;

  /// 构造这个后端（与选择同一份能力快照）；调用方用完 `close()`。
  TorrentBackend open() => _open();
}

/// 问到一个此刻不可用的后端（显式选的内置引擎缺运行库 / 下载服务还没备好路径）时给的
/// 后端：探测如实报 [reason]，列种子抛 [TorrentBackendUnreachable]，其余操作按
/// [TorrentBackend] 的容错契约返回失败值。它让
/// 「显式选的后端不可用」不必悄悄换成另一台后端（BUG-5731）。
final class UnavailableTorrentBackend
    with TorrentBackendWithoutOptionalOps
    implements TorrentBackend {
  const UnavailableTorrentBackend(this.reason);

  /// 不可用的原因（探测结果里交给用户看）。
  final String reason;

  @override
  Future<TorrentProbeOutcome> probeConnection() async =>
      TorrentProbeOutcome.failed(reason);

  @override
  Future<bool> prepareCategory(String category) async => false;

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async => false;

  /// 列不出来：按 [TorrentBackend.listTorrents] 的契约抛 [TorrentBackendUnreachable]，
  /// 不折叠成空列表（空列表 = 连上了确实没有，调用方会把它上面的任务判成丢失）。
  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async => throw TorrentBackendUnreachable(reason);

  /// 同 [listTorrents]：答不上来不是「种子里没文件」（[TorrentBackend.listFiles] 的契约）。
  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async =>
      throw TorrentBackendUnreachable(reason);

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async => TorrentStorageResult.failure(reason);

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async => TorrentStorageResult.failure(reason);

  @override
  void close() {}
}
