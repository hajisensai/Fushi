part of '../fushi_sync_server.dart';

//// 认证域（B3 按域拆出）：凭据校验（host token / peer token / legacy 行）、peer token 缓存，以及端点表
/// 判门时问 host 的那三件事（[_HostGateAuthority]）。判门本身不在这里：顺序与拒绝回包只在
/// `interconnect_module.dart` 的 [InterconnectGate] 实现一次（架构重构 A2）。
/// 公开入口（start / stop / invalidatePeerTokenCache）留在 [FushiSyncServer] 本体。
extension _FushiSyncServerAuth on FushiSyncServer {
  /// [password] 是哪一种有效凭据；无效回 null。共享 [_token] 多台设备共用；其余每一枚（per-peer token、
  /// `legacy-` 行 token、签给浏览器扩展的 token）都只属于一个持有者。
  Future<_CredentialOwner?> _identifyCredential(String password) async {
    try {
      // 兼容路径：共享 [_token] 仍受理（未重新配对的老设备继续可用，Never break
      // userspace）。常量时间比较防计时侧信道泄漏 token 前缀。
      if (_constantTimeEquals(
        Uint8List.fromList(utf8.encode(password)),
        Uint8List.fromList(utf8.encode(_token)),
      )) {
        return _CredentialOwner.shared;
      }
      // TODO-961 M1b：再比对任一未吊销的 per-peer token（含 legacy- 行，BUG-4393）。
      // 惰性加载 + 缓存，避免每请求打库；配对/吊销经 [invalidatePeerTokenCache]
      // 清缓存促重载，库换代按连接身份自动重读。
      final _CredentialSnapshot credentials = await _credentialSnapshot();
      final Uint8List pw = Uint8List.fromList(utf8.encode(password));
      for (final String peerToken in <String>[
        ...credentials.peerTokens,
        ...credentials.legacyPeerTokens,
      ]) {
        if (_constantTimeEquals(
          pw,
          Uint8List.fromList(utf8.encode(peerToken)),
        )) {
          return _CredentialOwner.device;
        }
      }
      for (final String extensionToken in credentials.extensionTokens) {
        if (_constantTimeEquals(
          pw,
          Uint8List.fromList(utf8.encode(extensionToken)),
        )) {
          return _CredentialOwner.browserExtension;
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// [password] 是某台**当前已配对**设备自己的专属 token 时回那台设备的稳定身份，否则 null：不认 legacy
  /// 共享 token，也不认 `legacy-` 行（BUG-4393：它与被它取代的共享 token 权限相同）。
  ///
  /// 身份 = 配对记录的 peerId（[_CredentialSnapshot.peerIdByToken]），不随重新配对轮换口令而变。只有
  /// 没接带 peerId 的凭据供给（[FushiSyncServer.pairedPeerTokensProvider]，测试装配）时配对记录里没有
  /// peerId 可取，身份取这枚口令的指纹。逐个常量时间比对，不提前返回。
  Future<String?> _pairedPeerIdentity(String password) async {
    final Uint8List supplied = Uint8List.fromList(utf8.encode(password));
    final _CredentialSnapshot credentials = await _credentialSnapshot();
    String? identity;
    for (final String peerToken in credentials.peerTokens) {
      if (_constantTimeEquals(
        supplied,
        Uint8List.fromList(utf8.encode(peerToken)),
      )) {
        identity =
            credentials.peerIdByToken[peerToken] ??
            _credentialFingerprint(peerToken);
      }
    }
    return identity;
  }

  /// 此刻全部已配对设备的「凭据指纹 → peerId」。按凭据指纹落过盘的归属记录（v1 种子租约）据此换算成
  /// 按 peerId 记（`PeerTorrentLeaseStore.resolveLegacyOwners`）。
  Future<Map<String, String>> _pairedPeerIdsByCredentialFingerprint() async =>
      <String, String>{
        for (final MapEntry<String, String> e
            in (await _credentialSnapshot()).peerIdByToken.entries)
          _credentialFingerprint(e.key): e.value,
      };

  /// 当前有效凭据快照（惰性加载 + 缓存 + 单飞）。无 provider 时 peer 集合为空——
  /// 只认共享 [_token]。
  ///
  /// 快照属于读它时的那一代库连接（[FushiSyncServer._peerCredentials]）：库换代后第一次取即按新库重读。
  /// 代际语义：加载期间若发生过 [invalidatePeerTokenCache] 或库换代，这份结果读于作废之前，丢弃并按
  /// 新代际重读；绝不把它写回缓存。加载失败照样抛给本次调用方，且不留在单飞槽里，下一个请求重新读。
  Future<_CredentialSnapshot> _credentialSnapshot() async {
    while (true) {
      final _PeerCredentialCache cache = _peerCredentials.value;
      final _CredentialSnapshot? cached = cache.snapshot;
      if (cached != null) return cached;
      final int gen = cache.generation;
      final Future<_CredentialSnapshot> loading = cache.loading ??=
          _loadCredentials();
      final _CredentialSnapshot loaded;
      try {
        loaded = await loading;
      } catch (_) {
        if (identical(cache.loading, loading)) cache.loading = null;
        rethrow;
      }
      if (gen == cache.generation) {
        cache.snapshot = loaded;
        if (identical(cache.loading, loading)) cache.loading = null;
        return loaded;
      }
    }
  }

  /// 优先 [FushiSyncServer.pairedPeerCredentialsProvider]（按 [interconnectPeerKindOf] 归类）；没接它时退回 [FushiSyncServer.pairedPeerTokensProvider]，全部当
  /// 已配对设备 token。
  Future<_CredentialSnapshot> _loadCredentials() async {
    final Future<Map<String, String>> Function()? credentials =
        pairedPeerCredentialsProvider;
    final Set<String> peerTokens = <String>{};
    final Set<String> legacyPeerTokens = <String>{};
    final Set<String> extensionTokens = <String>{};
    final Map<String, String> peerIdByToken = <String, String>{};
    if (credentials != null) {
      for (final MapEntry<String, String> e in (await credentials()).entries) {
        switch (interconnectPeerKindOf(e.key)) {
          case InterconnectPeerKind.device:
            peerTokens.add(e.value);
            peerIdByToken[e.value] = e.key;
          case InterconnectPeerKind.legacyDevice:
            legacyPeerTokens.add(e.value);
          case InterconnectPeerKind.browserExtension:
            extensionTokens.add(e.value);
        }
      }
    } else {
      final Future<Set<String>> Function()? provider = pairedPeerTokensProvider;
      if (provider != null) peerTokens.addAll(await provider());
    }
    return _CredentialSnapshot(
      sharedToken: _token,
      peerTokens: peerTokens,
      legacyPeerTokens: legacyPeerTokens,
      extensionTokens: extensionTokens,
      peerIdByToken: peerIdByToken,
    );
  }

  /// [caller] 在设备备份命名空间里能写的设备目录名（[backupDeviceKey] of 它的 peerId）；认不出是哪台设备
  /// （没凭据、共享口令、`legacy-` 行、浏览器扩展、没接带 peerId 的凭据供给）回 null。逐个常量时间比对，同
  /// [_identifyCredential]。
  Future<String?> _callerBackupDeviceKey(InterconnectCaller? caller) async {
    final String? token = caller?.deviceToken;
    if (token == null) return null;
    final Uint8List supplied = Uint8List.fromList(utf8.encode(token));
    final _CredentialSnapshot credentials = await _credentialSnapshot();
    String? peerId;
    for (final MapEntry<String, String> e
        in credentials.peerIdByToken.entries) {
      if (_constantTimeEquals(
        supplied,
        Uint8List.fromList(utf8.encode(e.key)),
      )) {
        peerId = e.value;
      }
    }
    return peerId == null ? null : backupDeviceKey(peerId);
  }

  /// 签发者指纹仍在当前凭据快照里（共享 token 恒在；peer / legacy 行被吊销即不在）。
  Future<bool> _issuerStillValid(String? issuer) async =>
      issuer != null &&
      (await _credentialSnapshot()).fingerprints.contains(issuer);
}

/// 一枚有效凭据归谁：host 的共享口令（多台设备共用，分不出是谁）、某一台设备自己的 token，还是签给浏览器
/// 扩展的 token（作用域只到扩展的端点）。
enum _CredentialOwner { shared, device, browserExtension }

/// 端点表判门时问 host 的三件事：是不是 HTTPS、这条请求的 Basic 凭据是谁、请求怎么包。
///
/// **全服务器只有 [authenticate] 读 `Authorization` 头**：「调用方是谁」（是不是已配对设备、凭据指纹）
/// 一律从它产出的 [InterconnectCaller] 取，handler 收到的请求里这个头已被摘掉。
final class _HostGateAuthority implements InterconnectGateAuthority {
  const _HostGateAuthority(this._server);

  final FushiSyncServer _server;

  @override
  bool get tlsEnabled => _server._securityContext != null;

  @override
  Future<InterconnectCaller?> authenticate(shelf.Request request) async {
    final String? header = request.headers['authorization'];
    final String? password = header == null ? null : _basicPassword(header);
    final _CredentialOwner? owner = password == null
        ? null
        : await _server._identifyCredential(password);
    if (password == null || owner == null) return null;
    return InterconnectCaller(
      credentialFingerprint: _credentialFingerprint(password),
      password: password,
      sharedCredential: owner == _CredentialOwner.shared,
      scope: owner == _CredentialOwner.browserExtension
          ? InterconnectCredentialScope.browserExtension
          : InterconnectCredentialScope.full,
      pairedPeerIdentity: () => _server._pairedPeerIdentity(password),
    );
  }

  @override
  InterconnectRequest request(shelf.Request raw, String path) =>
      InterconnectRequest(
        raw: raw,
        path: path,
        hostId: _server.hostId,
        streams: _server._mediaStreams,
      );
}

// ── 本域私有的顶层 helper（原 FushiSyncServer 的 private static；extension 体内看不到
//    宿主类的 static，故提到库顶层）。

String? _basicPassword(String header) {
  if (!header.startsWith('Basic ')) return null;
  try {
    final String decoded = utf8.decode(
      base64Decode(header.substring('Basic '.length)),
    );
    final int colonIdx = decoded.indexOf(':');
    return colonIdx < 0 ? null : decoded.substring(colonIdx + 1);
  } catch (_) {
    return null;
  }
}
