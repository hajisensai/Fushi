/// 互联 host 的运行时（架构重构 A4，审计 host-lifecycle-runtime-fork）。
///
/// [FushiSyncServer] 只是一个 HTTP 处理器。它周围那一圈——配对落库、凭据源、P2P 隧道挂接、TLS 身份、
/// 绑端口前的清理——以前由宿主各写一份：app 的 `FushiServerController` 与无头端的 `headless_host.dart`
/// 逐字抄了 `_serializeP2p` / `_attachP2p` / `_detachP2p` / `_persistPairedPeer` /
/// `_loadPairedPeerCredentials`，后来一侧补了开关竞态的守卫、另一侧没跟上。现在这一圈只有这里一份，
/// 宿主只给三样：数据库连接的取法、P2P 端点的操作口与开关的读法、装配（[FushiHostAssembly]，其中配对
/// 落库 / 凭据 / 附加地址三个槽位直接接本对象的同名方法）。
///
/// P2P 用「期望状态对账」：开关变了、中继换了、server 起停，宿主只说一声 [reconcileP2p]（或由
/// [start] / [stop] 代说）；对账在一条串行队列里跑，开头现读开关，每个 await 之后核对代号
/// （[_p2pGeneration]）——期间只要又有人说过一声，这一趟就作废、撤掉已做的半截，由排在后面的那一趟按
/// 最新状态重做。以前散在三处的「再读一次开关 / 还是不是这台 server」就是这个代号。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_extension_tokens.dart';
import 'package:fushi_engine/sync/interconnect_file_box_prune.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart';

/// host 侧 P2P 隧道端点的操作口：运行时只经它挂载 / 卸载 / 换中继，且一律在串行队列里调用。
/// `InterconnectP2pNode` 只有私有构造，测试造不出假 node，所以监听收进接口、接口不暴露 node。
abstract interface class InterconnectP2pHostPort {
  /// 确保端点已启动；启动失败 → false（原生库加载不了则抛，带库名与试过的路径）。
  Future<bool> ensure();

  /// 把隧道入站流量转到本机信任区监听口。
  void hostListen(int port);

  /// 停止接受入站隧道。
  void hostStop();

  /// 信任区监听口上某条连接的隧道对端 NodeId。
  String? hostPeer(int remotePort);

  /// 地址集里本机的 P2P 地址。
  List<InterconnectHostAddress> hostAddresses({required bool tls});

  /// 中继配置变了：关掉旧端点，下次 [ensure] 按新配置重建。
  Future<void> restart();

  /// 隧道卸下之后：端点只为 host 而开的宿主（无头端）在这里关掉它，不再连公共中继；端点还要给
  /// client 选路用的宿主（app）什么都不做。
  Future<void> release();
}

/// 互联 host 的 TLS 身份（自签证书，必要时生成）。
final class InterconnectHostTls {
  const InterconnectHostTls._({
    required this.securityContext,
    required this.fingerprintSha256,
    required this.chromeRejectedLegacyCertificate,
  });

  /// 加载（没有就生成）[dataDir] 下的自签证书身份。
  static Future<InterconnectHostTls> load({required String dataDir}) async {
    final FushiTlsIdentity identity = await FushiTlsIdentityStore(
      dataDir: dataDir,
    ).loadOrCreate();
    return InterconnectHostTls._(
      securityContext: SecurityContext()
        ..useCertificateChainBytes(utf8.encode(identity.certificatePem))
        ..usePrivateKeyBytes(utf8.encode(identity.privateKeyPem)),
      fingerprintSha256: identity.fingerprintSha256,
      chromeRejectedLegacyCertificate:
          FushiTlsIdentityStore.isChromeRejectedLegacyCertificate(
            identity.certificatePem,
          ),
    );
  }

  final SecurityContext securityContext;

  /// 证书 SHA-256 指纹（aa:bb:..），随配对响应回传给 client 做 TOFU 钉扎。
  final String fingerprintSha256;

  /// 已落盘的证书是 BUG-4985 之前的旧格式（Chrome 拒收）。
  final bool chromeRejectedLegacyCertificate;
}

/// 吊销一台已配对设备：删配对行，连同它的「我的设备」标记与设备钥匙指纹。返回是否真的删了行。
/// host 没在跑时（CLI）直接调它；在跑时走 [InterconnectHostRuntime.revokePeer]，那边还会让 server
/// 重读凭据。签给浏览器扩展的凭据不是设备：那些 id 在这里删不掉（走 [revokeBrowserExtensionToken]）。
Future<bool> revokeInterconnectPairedPeer(
  FushiDatabase db,
  String peerId,
) async {
  final InterconnectPeerKind kind = interconnectPeerKindOf(peerId);
  if (kind == InterconnectPeerKind.browserExtension) return false;
  return db.writeLockedTransaction(() async {
    final InterconnectOwnerDeviceStore owners = InterconnectOwnerDeviceStore(
      db,
    );
    final int deleted = await db.revokePairedPeer(peerId);
    if (deleted > 0 && kind == InterconnectPeerKind.device) {
      // 没有钥匙就没有可核对的身份：不留退役记录，否则这台设备再也证明不了自己、永远配不回来。
      final String? key = (await owners.deviceKeyFingerprints())[peerId];
      if (key != null) {
        final Map<String, String> records = await owners.retiredDeviceKeys();
        records[peerId] = key;
        await owners.saveRetiredDeviceKeys(records);
      }
    }
    await owners.forgetPeer(peerId);
    return deleted > 0;
  });
}

@hostAssembly
final class InterconnectHostRuntime {
  InterconnectHostRuntime({
    required FushiDatabase Function() database,
    required InterconnectP2pHostPort p2p,
    required Future<bool> Function() p2pEnabled,
    required String? Function() p2pEndpointFailureText,
    required void Function() onP2pChanged,
    required void Function() onPairedPeersChanged,
  }) : _database = database,
       _p2p = p2p,
       _p2pEnabled = p2pEnabled,
       _p2pEndpointFailureText = p2pEndpointFailureText,
       _onP2pChanged = onP2pChanged,
       _onPairedPeersChanged = onPairedPeersChanged;

  /// 每次现取连接：host 起来之后库会换代（切档案 / 恢复备份 / 迁移数据目录）。
  final FushiDatabase Function() _database;
  final InterconnectP2pHostPort _p2p;

  /// 「允许经 P2P 隧道远程连接」此刻开没开（app 读偏好，无头端读配置）；每趟对账开头现读。
  final Future<bool> Function() _p2pEnabled;

  /// 端点起不来（[InterconnectP2pHostPort.ensure] 回 false）时记进 [p2pLastError] 的话；回 null = 不记
  /// （端点自己已留痕）。
  final String? Function() _p2pEndpointFailureText;

  /// P2P 状态（挂上 / 卸下 / 出错）变了。
  final void Function() _onP2pChanged;

  /// 配对表变了（新配对 / 吊销）。
  final void Function() _onPairedPeersChanged;

  FushiSyncServer? _server;

  /// 正在跑的 server；没起 = null。
  FushiSyncServer? get server => _server;

  // ── 起停 ──────────────────────────────────────────────────────────────

  /// 绑端口并接管 [server]：先清掉同步根下已无人读取的客户端文件箱（BUG-4991，绑端口前跑，不和
  /// WebDAV 写竞争），绑上之后按当前开关对账一次 P2P。绑端口失败原样抛出，此时本对象不持有它。
  /// P2P 挂不上不算启动失败：原因记在 [p2pLastError]。
  Future<void> start(FushiSyncServer server) async {
    if (_server != null) {
      throw StateError('InterconnectHostRuntime 已经有一台在跑的 server');
    }
    await pruneDeadInterconnectFileBox(server.syncDataDir);
    await server.start();
    _server = server;
    await reconcileP2p();
  }

  /// 停下当前 server（没有就什么都不做）：先把隧道卸下（排在所有在飞的对账之后），再关 server。
  Future<void> stop() async {
    final FushiSyncServer? server = _server;
    if (server == null) return;
    _server = null;
    _p2pGeneration++;
    await _serializeP2p(() => _detachP2p(server));
    await server.stop();
  }

  /// 进程即将退出的快速停机：不等 server 关完（进程终止会回收 socket），只摘句柄。
  void abandonForExit() {
    final FushiSyncServer? server = _server;
    _server = null;
    _p2pGeneration++;
    unawaited(server?.stop());
  }

  // ── 配对落库与凭据 ────────────────────────────────────────────────────

  /// 装配的 `onPeerPaired`：confirm 成功后把一台设备的专属凭据 upsert 进配对表（peerId 唯一，重复
  /// 配对同一台只轮换 token），并按**本次会话**的结论显式重写它的设备钥匙指纹与「我的设备」标记
  /// （不沿用这台 peerId 以前的任何标记，PR #2258 审查问题 1）。token 是敏感凭据，不写日志。
  /// server 自己会在回调返回后让凭据缓存失效，这里不重复。
  Future<void> persistPairedPeer(
    FushiPairedPeerRegistration registration,
  ) async {
    final FushiDatabase db = _database();
    await db.writeLockedTransaction(() async {
      final InterconnectOwnerDeviceStore owners = InterconnectOwnerDeviceStore(
        db,
      );
      final String id = registration.peerId;
      final FushiPairedPeerRow? current = (await db.getPairedPeers())
          .where((FushiPairedPeerRow row) => row.peerId == id)
          .firstOrNull;
      final Map<String, String> records = await owners.retiredDeviceKeys();
      final String? retired = records[id];
      if (current != null || retired != null) {
        registration.requireContinuity(
          currentToken: current?.token,
          registeredKey: current == null
              ? retired
              : (await owners.deviceKeyFingerprints())[id],
        );
      }
      await db.upsertPairedPeer(
        FushiPairedPeersCompanion.insert(
          peerId: registration.peerId,
          token: registration.token,
          pairedAtMs: DateTime.now().millisecondsSinceEpoch,
          deviceName: Value<String?>(registration.deviceName),
          lastSeenIp: Value<String?>(registration.remoteAddress),
        ),
      );
      await owners.recordPairing(registration);
      if (retired != null) {
        records.remove(id);
        await owners.saveRetiredDeviceKeys(records);
      }
    });
    _peerNames.built?.forget();
    engineLog.logDiagnostic(
      'InterconnectHostRuntime',
      'paired: ${registration.deviceName ?? registration.peerId}',
    );
    _onPairedPeersChanged();
  }

  /// 装配的 `pairedPeerCredentialsProvider`：全部未吊销的已配对设备凭据（peerId → 持有者出示的口令，
  /// [presentedPeerCredential]）。吊销 = 删行，所以读全表（含签给浏览器扩展的凭据）；server 按
  /// [interconnectPeerKindOf] 归类（BUG-4393）。
  Future<Map<String, String>> loadPairedPeerCredentials() async {
    final List<FushiPairedPeerRow> peers = await _database().getPairedPeers();
    return <String, String>{
      for (final FushiPairedPeerRow p in peers)
        p.peerId: presentedPeerCredential(p),
    };
  }

  /// 吊销一台已配对设备，返回是否真的删了。删后让 server 重读凭据：该设备下一次请求即 401。
  Future<bool> revokePeer(String peerId) async {
    final bool deleted = await revokeInterconnectPairedPeer(
      _database(),
      peerId,
    );
    if (deleted) _credentialsChanged();
    return deleted;
  }

  /// 签一枚浏览器扩展凭据（[name] 见 [normalizeBrowserExtensionTokenName]，null = 不起名字）。token 只从这里
  /// 返回一次，之后哪儿都查不到；在跑的 server 立即认它。
  Future<({BrowserExtensionToken entry, String token})> issueExtensionToken({
    required String? name,
  }) async {
    final ({BrowserExtensionToken entry, String token}) issued =
        await insertBrowserExtensionToken(
          _database(),
          name: normalizeBrowserExtensionTokenName(name),
          now: DateTime.now(),
        );
    engineLog.logDiagnostic(
      'InterconnectHostRuntime',
      'extension token issued: ${issued.entry.name ?? issued.entry.id}',
    );
    _credentialsChanged();
    return issued;
  }

  /// 吊销一枚浏览器扩展凭据，返回是否真的删了（设备的 peerId 在这里删不掉）。它派生的词典媒体 key、音频票
  /// 一起失效。
  Future<bool> revokeExtensionToken(String id) async {
    final bool deleted = await revokeBrowserExtensionToken(_database(), id);
    if (deleted) _credentialsChanged();
    return deleted;
  }

  /// 凭据表变了：作废设备名缓存与 server 的凭据快照（下一个请求即按新表判），再通知宿主。
  void _credentialsChanged() {
    _peerNames.built?.forget();
    _server?.invalidatePeerTokenCache();
    _onPairedPeersChanged();
  }

  /// 库换代了（切档案 / 恢复备份 / 重试开库 / 迁移数据目录）：[_database] 从此交出另一条连接，配对表
  /// 可能完全不同。从库派生的状态不靠这一声作废——server 的已配对凭据快照与本对象的 token → 设备名缓存
  /// 都按连接身份建与失效（`library_generation.dart`），换代后第一次读就按新库重读。这一声只做一件
  /// 「主动」的事：让宿主重拉已配对设备列表（界面上的列表不会自己再读一次库）。宿主在新一代连接就位时
  /// 调（app：`AppModel._beginDatabaseSession`；无头端的库不换代）。
  void databaseGenerationChanged() => _onPairedPeersChanged();

  /// 持 [token] 的已配对设备配对时自报的名字；认不得这枚 token、或它没报名字 → null。
  /// 认不得的 token（刚配对的设备）重读一次配对表，其余走缓存，不每次写入都打库。缓存按连接身份建：
  /// 连接换了就整份重读。
  Future<String?> peerDeviceNameForToken(String token) async {
    final _PeerNameCache cache = _peerNames.value;
    String? name = cache.byToken?[token];
    name ??= (await cache.load())[token];
    return (name == null || name.isEmpty) ? null : name;
  }

  /// token → 配对时自报的设备名，属于读它的那一代库连接。
  late final LibraryBound<FushiDatabase, _PeerNameCache> _peerNames =
      LibraryBound<FushiDatabase, _PeerNameCache>(
        connection: _database,
        build: _PeerNameCache.new,
        retire: (_PeerNameCache stale) => stale.forget(),
      );

  // ── P2P 隧道 ──────────────────────────────────────────────────────────

  /// 装配的 `extraAddressesProvider`：隧道挂着时是 `p2p://` 地址，没挂是空。
  List<InterconnectHostAddress> extraAddresses() =>
      _p2pAddresses?.call() ?? const <InterconnectHostAddress>[];

  List<InterconnectHostAddress> Function()? _p2pAddresses;

  /// 隧道此刻挂着。
  bool get p2pAttached => _p2pAttachedTo != null;
  FushiSyncServer? _p2pAttachedTo;

  /// 最近一趟 P2P 动作为什么失败；下一趟开始时清掉，null = 没失败。失败不影响 host 本身，但宿主
  /// 必须让人看得到（app 显示在开关下面，无头端进 `p2pStatus`）：原生库加载不了是部署缺陷，不能只进日志。
  String? get p2pLastError => _p2pLastError;
  String? _p2pLastError;

  /// 每次「期望状态可能变了」加一：在飞的那趟对账据此作废。
  int _p2pGeneration = 0;
  Future<void> _p2pOps = Future<void>.value();

  /// 开关 / server 变了：按最新状态对账。返回时这一趟（以及排在它之前的）已经落地。
  Future<void> reconcileP2p() {
    _p2pGeneration++;
    return _serializeP2p(_reconcileP2p);
  }

  /// 中继配置变了：卸下隧道、重建端点（NodeId 不变，私钥是持久的），再按开关挂回去。
  Future<void> restartP2pEndpoint() {
    _p2pGeneration++;
    final FushiSyncServer? server = _server;
    unawaited(
      _serializeP2p(() async {
        if (server != null) await _detachP2p(server);
        await _p2p.restart();
      }),
    );
    return reconcileP2p();
  }

  Future<void> _serializeP2p(Future<void> Function() op) {
    final Future<void> next = _p2pOps.then((_) {
      _p2pLastError = null;
      return op();
    });
    _p2pOps = next.then<void>(
      (_) {},
      onError: (Object e, StackTrace st) {
        engineLog.log('InterconnectHostRuntime.p2p', e, st);
        _p2pLastError = '$e';
        _onP2pChanged();
      },
    );
    return _p2pOps;
  }

  Future<void> _reconcileP2p() async {
    final int generation = _p2pGeneration;
    bool stale() => generation != _p2pGeneration;
    final FushiSyncServer? server = _server;
    // 没有 server 时没有可挂的东西；卸下由 [stop] 自己排进队列。
    if (server == null) return;
    // 只监听本机的 host 地址集为空、对外不可达：开隧道等于给公网单开一扇门。
    final bool wanted = server.listensBeyondLoopback && await _p2pEnabled();
    if (stale()) return;
    if (!wanted) {
      if (_p2pAttachedTo != null) {
        await _detachP2p(server);
      } else {
        // 没挂着也要交还端点：上一趟可能起了端点就作废了，开关关着时不该还连着公共中继。
        await _p2p.release();
      }
      return;
    }
    if (identical(_p2pAttachedTo, server)) return;
    final bool ready = await _p2p.ensure();
    if (stale()) return;
    if (!ready) {
      _p2pLastError = _p2pEndpointFailureText();
      _onP2pChanged();
      return;
    }
    // 身份解析器随监听口一起给（限流按隧道对端 NodeId 分桶）；查当前端点而不是捕获这一个——换中继
    // 会重建端点。
    final int port = await server.startP2pListener(peerResolver: _p2p.hostPeer);
    if (stale()) {
      // 这一趟作废了：刚开的信任区监听口收回去，后面那一趟按最新状态决定开不开。
      await server.stopP2pListener();
      return;
    }
    // 最后一次核对之后到 hostListen 之间没有 await（BUG-4396）。
    _p2p.hostListen(port);
    _p2pAddresses = () => _p2p.hostAddresses(tls: server.usesTls);
    _p2pAttachedTo = server;
    _onP2pChanged();
  }

  /// 卸下：停入站 → 摘地址集 → 关信任区监听口 → 交还端点。对没挂的状态幂等。
  Future<void> _detachP2p(FushiSyncServer server) async {
    final bool wasAttached = _p2pAttachedTo != null;
    _p2pAttachedTo = null;
    _p2p.hostStop();
    _p2pAddresses = null;
    await server.stopP2pListener();
    await _p2p.release();
    if (wasAttached) _onP2pChanged();
  }
}

/// 一代库连接的 token → 设备名表（[InterconnectHostRuntime.peerDeviceNameForToken]）。
final class _PeerNameCache {
  _PeerNameCache(this._db);

  final FushiDatabase _db;

  /// 没加载 / 已作废 → null。没自报名字的记成空串（认得、但没名字），下次不必为它重读。
  Map<String, String>? byToken;

  Future<Map<String, String>> load() async {
    final Map<String, String> names = <String, String>{
      for (final FushiPairedPeerRow p in await _db.getPairedPeers())
        presentedPeerCredential(p): p.deviceName ?? '',
    };
    return byToken = names;
  }

  void forget() => byToken = null;
}
