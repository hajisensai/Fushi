part of '../interconnect_sync_backend.dart';

/// host 服务端点：词典 / SRS / 服务配置 / 来源共享 / Profile / 主机更新 / 封面 / 清单读取。
///
/// 这里只有端点代码：建请求、读应答、解析。会话（选哪台 host）、凭据、钉扎、超时与
/// 换地址都在 [_InterconnectSession] 的请求漏斗里，经 `InterconnectHostChannel` 出去。
mixin _HostServiceEndpoints on _InterconnectSession
    implements SourceShareRemote, RemoteCoverFetcher {
  // ── Live library (interconnect-only) ──────────────────────────────
  // host 升级为「库感知」后，client 直读对端实时词典，彻底不经 __dictionaries__。
  // 无旧设备，互联恒走 live（无能力探测）；分流由 orchestrator 按后端类型判定。

  /// 复习同步快速通道（设计 §6.3）：长轮询 host 的 `GET /api/srs/changes?after=<令牌>`，host 那边有新的复习数据
  /// 落地（别的设备写了 head / host 自己发布了）就立刻返回新令牌，否则最多挂 25 s 回原令牌。老 host 没有这个
  /// 端点（404）返回 null，调用方退回只靠定时同步。回答里的 `own`（BUG-4382）：这段推进全是本机自己写 head 引起的；
  /// 老 host 不给就按 false（照常同步）。
  Future<SrsChangePoll?> waitSrsChanges(int? after) async {
    await _ensureResolved();
    final Uri uri = Uri.parse('$_apiBase/api/srs/changes').replace(
      queryParameters: after == null
          ? null
          : <String, String>{'after': '$after'},
    );
    final _HostRequest req = _request('GET', uri.toString());
    // host 最多挂 25 s；多给一点余量，别把正常的挂起当超时。
    final _HostReply res = await _send(
      req,
      timeout: const Duration(seconds: 40),
    );
    if (res.statusCode == 404) {
      return null;
    }
    if (res.statusCode >= 400) {
      _checkStatus(
        res.statusCode,
        'GET /api/srs/changes',
        serverReason: res.errorBody,
      );
    }
    final Object? decoded = jsonDecode(res.text);
    if (decoded is! Map) return null;
    final int? token = (decoded['token'] as num?)?.toInt();
    if (token == null) return null;
    return SrsChangePoll(token, ownOnly: decoded['own'] == true);
  }

  /// host 自己是否已加入复习同步 v2（BUG-4320，[kSrsSyncStatusPath]）。host 没确认首次 v2 同步前既不发布自己的
  /// 复习数据、也不并入本机写过去的段：本机这一轮「成功」却收不到任何东西，调度器据此提示而不是说「全部已同步」。
  /// null = host 不报告（无头服务端 / 老 host 没有首次确认这一步，端点 404）。网络 / 鉴权失败照常抛。
  Future<bool?> hostSrsSyncJoined() async {
    await _ensureResolved();
    final _HostRequest req = _request('GET', '$_apiBase$kSrsSyncStatusPath');
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return null;
    }
    if (res.statusCode >= 400) {
      _checkStatus(
        res.statusCode,
        'GET $kSrsSyncStatusPath',
        serverReason: res.errorBody,
      );
    }
    final Object? decoded = jsonDecode(res.text);
    return decoded is Map ? decoded['joined'] as bool? : null;
  }

  /// Pulls the host-owned service configuration over the pinned HTTPS session.
  /// HTTP/shared-token sessions are rejected by the server rather than silently
  /// downgrading API keys to plaintext transport.
  ///
  /// 拉不到快照的两种原因分开返回（[RemoteServiceConfigPull]）：明文会话是**本地已知**
  /// 的「这条链路上 host 按设计不给」，调用方不该再去问能力表；端点 404 才可能是对端
  /// 版本过旧（或 host 关了该能力），要不要报由调用方按能力位判。
  Future<RemoteServiceConfigPull> getRemoteServiceConfig() async {
    await _ensureResolved();
    // 明文会话上这个端点**必然**是 403（host 侧 `HTTPS required for service
    // config`），因为 API key 不允许降级到明文传输——这是有意的拒绝，不是故障。
    // 而 TLS 默认是关的（`SyncRepository.getServerTlsEnabled()` 默认 false，存量
    // host 一律保持明文），照样发请求只会让每一轮同步都收到一条
    // `SyncAuthError: Authentication failed`，把「同步完成」永久挂上「N 项失败」，
    // 并且把用户引去反复重配 token——而 token 根本没问题（BUG-1311）。
    //
    // 答案本地就已知，别问——连能力表也不必问：host 在 /api/capabilities 上广播的
    // `serviceConfig: _securityContext != null && ...` 在明文链路上同样是 false。
    if (Uri.tryParse(_apiBase)?.scheme != 'https') {
      return const RemoteServiceConfigPlaintextSession();
    }
    final _HostRequest req = _request('GET', '$_apiBase$_serviceConfigPath');
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return const RemoteServiceConfigEndpointMissing();
    }
    if (res.statusCode >= 400) {
      // BUG-1323：host 对这个端点的拒绝是**有理由的**（明文 → `HTTPS required for
      // service config`；未配对 → `Paired-device token required`）。把响应体读出来
      // 当拒绝原因传下去，否则用户只会看到一句与事实不符的「登录已过期」。
      // 只在错误路径读——成功路径下面那行还要拿完整 body 解 JSON。
      _checkStatus(
        res.statusCode,
        'GET $_serviceConfigPath',
        serverReason: res.errorBody,
      );
    }
    final String body = res.text;
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('Invalid service config response');
    }
    return RemoteServiceConfigReceived(
      InterconnectServiceConfigSnapshot.fromJson(
        decoded.cast<String, Object?>(),
      ),
    );
  }

  /// 互联「来源共享」目录（`interconnect_source_share.dart`）。明文会话、旧 host（404）、
  /// host 关着、本机不是 host 的「我的设备」（403 带短码）一律 null：这些都是「对端此刻不给」，
  /// 不是故障，不进同步失败计数（同 [getRemoteServiceConfig] 的 BUG-1311 理由）。
  @override
  Future<InterconnectSourceShareCatalog?> getRemoteSourceShareCatalog() async {
    await _ensureResolved();
    if (Uri.tryParse(_apiBase)?.scheme != 'https') return null;
    final _HostRequest req = _request(
      'GET',
      '$_apiBase$kInterconnectSourceSharePath',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return null;
    }
    if (res.statusCode == 403) {
      final SyncErrorBody? body = res.errorBody;
      // 「不是我的设备」是端点表的判门拒绝；「关着」是 handler 的业务拒绝（`{"error":"disabled"}`）。
      if (body?.denial == InterconnectDenial.notOwnerDevice ||
          (body?.reason ?? '').contains('disabled')) {
        return null;
      }
      _checkStatus(
        res.statusCode,
        'GET $kInterconnectSourceSharePath',
        serverReason: body,
      );
    }
    if (res.statusCode >= 400) {
      _checkStatus(
        res.statusCode,
        'GET $kInterconnectSourceSharePath',
        serverReason: res.errorBody,
      );
    }
    final Object? decoded = jsonDecode(res.text);
    if (decoded is! Map) {
      throw const FormatException('Invalid source share response');
    }
    return InterconnectSourceShareCatalog.fromJson(
      decoded.cast<String, Object?>(),
    );
  }

  /// 来源共享里的一个插件包（zip 字节，上限 [kInterconnectSourceSharePackageMaxBytes]）。
  @override
  Future<Uint8List> getRemoteSourceSharePackage(String kind, String id) async {
    await _ensureResolved();
    final Uri uri = Uri.parse(
      '$_apiBase$kInterconnectSourceSharePackagePath',
    ).replace(queryParameters: <String, String>{'kind': kind, 'id': id});
    final _HostRequest req = _request('GET', uri.toString());
    final _HostReply res = await _send(req);
    if (res.statusCode >= 400) {
      _checkStatus(
        res.statusCode,
        'GET $kInterconnectSourceSharePackagePath',
        serverReason: res.errorBody,
      );
    }
    final Uint8List bytes = res.bodyBytes;
    if (bytes.length > kInterconnectSourceSharePackageMaxBytes) {
      throw const FormatException('Source share package too large');
    }
    return bytes;
  }

  /// BUG-3147：一次性动作（配置上传/下载）的会话入口——先按 [repo] 里**此刻**的配对
  /// 配置重载会话，再发请求。
  ///
  /// 其余消费点（书架 / 视频页 / 首页 / 同步编排）都先 [restoreAuth] 再用本单例，只有
  /// 配置传输两条路漏了：它们拿的是进程里上一次 [_loadConfig] 留下的候选与凭据。重新
  /// 配对只改库、不碰这个单例，所以旧 token 一直被拿去打 host → 401 →「配对凭据被
  /// 拒」；直到某次词典同步之类走编排的操作顺手 [restoreAuth] 了，才「莫名其妙好了」
  /// ——这就是 issue #1997 里「词典同步是配置同步的前置条件」的假象。
  ///
  /// [restoreAuth] 自带配置签名判据（BUG-1183）：配置没变就保留已探明的会话，不会白
  /// 白重探。一台对端都没配置时如实抛「未配对」，不再落到 401 的错误归因上。
  Future<void> _reloadSessionFrom(SyncRepository repo) async {
    if (!await restoreAuth(repo)) {
      throw SyncAuthError(
        'Fushi server credentials not configured',
        kind: SyncAuthFailureKind.pairingNotConfigured,
      );
    }
  }

  /// 拉取 host 当前激活 Profile 的分享 JSON（互联「下载配置」动作）。
  ///
  /// 与 [getRemoteServiceConfig] 同一条安全边界：整份配置只在 pinned HTTPS 会话上传
  /// 输，明文会话上 host 必然 403，所以本地就短路返回 null（同 BUG-1311 的判断：答案
  /// 本地已知，别拿一条注定被拒的请求把每轮同步挂上「N 项失败」）。
  ///
  /// 返回 null 的三种情形归一为「对端不提供此能力」：明文会话 / 老 host 404 /
  /// host 未接线该能力 404。host **开关关着**是 403（不是 404）——那不是「不支持」，
  /// 而是对端明确拒绝，必须如实报给用户，故抛 [InterconnectProfileRejected]。
  ///
  /// BUG-3147：[repo] 必填，进来先 [_reloadSessionFrom]——本类是单例，这个按钮又不经
  /// 任何同步编排，不重载就会拿进程里那份旧会话（重新配对之前的 token / 地址）去打
  /// host，host 回 401，用户看到「配对凭据被拒」，再怎么重新配对都没用。
  Future<String?> getRemoteProfileJson({required SyncRepository repo}) async {
    await _reloadSessionFrom(repo);
    await _ensureResolved();
    if (Uri.tryParse(_apiBase)?.scheme != 'https') return null;
    final _HostRequest req = _request(
      'GET',
      '$_apiBase$kInterconnectProfilePath',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return null;
    }
    await _checkProfileResponse(res, 'GET $kInterconnectProfilePath');
    return res.text;
  }

  /// 把本机的 Profile 分享 JSON 推给 host（互联「上传配置」动作）。
  ///
  /// 返回 host 上新建的 Profile 名；host 不提供该能力（老 host / 未接线）返回 null，
  /// 由调用方翻成「对端不支持」。host 开关关着 / 明文会话 / 未配对一律抛
  /// [InterconnectProfileRejected]，携带 host 给的拒绝码。
  ///
  /// [repo] 的用途同 [getRemoteProfileJson]（BUG-3147）。
  Future<String?> putRemoteProfileJson(
    String json, {
    required SyncRepository repo,
  }) async {
    await _reloadSessionFrom(repo);
    await _ensureResolved();
    if (Uri.tryParse(_apiBase)?.scheme != 'https') return null;
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase$kInterconnectProfilePath',
    );
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(json));
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return null;
    }
    await _checkProfileResponse(res, 'PUT $kInterconnectProfilePath');
    final Object? decoded = jsonDecode(res.text);
    if (decoded is! Map) {
      throw const FormatException('Invalid profile upload response');
    }
    final Object? name = decoded['name'];
    return name is String ? name : '';
  }

  /// 配置搬运的错误响应：带 `{"error": code}` 的是 host 的明确拒绝 →
  /// [InterconnectProfileRejected]（UI 按码给本地化原因，反馈 G-ebgSnoK8）；其余
  /// （401 配对失效、老 host 的自由文本等）交给统一的 [WebDavOps.checkStatus]。
  Future<void> _checkProfileResponse(_HostReply res, String label) async {
    if (res.statusCode < 400) return;
    final SyncErrorBody? body = res.errorBody;
    final InterconnectProfileDenial? denial =
        parseInterconnectProfileDenialBody(body?.reason ?? '');
    if (denial != null) {
      throw InterconnectProfileRejected(denial, statusCode: res.statusCode);
    }
    _checkStatus(res.statusCode, label, serverReason: body);
  }

  /// 互联「主机版本」：取 host 的 app 版本、可用更新与更新进度（反馈 Pp8XPyve0N）。
  ///
  /// `status` 为 null = host 不提供远程更新（老 host / 无头服务端 404）。host 明确拒绝
  /// （未开开关 / 共享 token / 平台不支持）抛 [HostUpdateRejected]，其余错误照
  /// [WebDavOps.checkStatus] 抛。响应里的 `nonce` 是下一次 [triggerRemoteHostUpdate]
  /// 要带的一次性票据。[refresh] = 让 host 先（节流地）去更新源查一次。
  ///
  /// 与配置搬运不同，这里不要求 https：只读版本号不敏感，触发另有一次性 nonce +
  /// host 开关几道门（明文会话上的 token 本就在同一信任级别；不按来源网络区分）。
  ///
  /// 应答带上答话那台 host 的身份（[connectedHostIdentity] 口径）。本类是单例、会话
  /// 落在「此刻可达的那台」上：已配对多台 host 时，前后两次调用可能问到不同的 host。
  /// [onlyHost] 非 null = 只认这台——会话此刻连的是另一台时抛 [HostUpdateOtherHost]，
  /// 不发请求（BUG-4457：跟踪一轮更新期间被更新的 host 在重启，会话换到另一台，
  /// 它的版本号被当成「已更新到 X」）。
  Future<HostUpdateAnswer> getRemoteHostUpdateStatus({
    required SyncRepository repo,
    bool refresh = false,
    String? onlyHost,
  }) async {
    await _reloadSessionFrom(repo);
    await _ensureResolved();
    final String host = _hostUpdateSessionHost(onlyHost);
    final _HostRequest req = _request(
      'GET',
      '$_apiBase$kHostUpdatePath${refresh ? '?refresh=1' : ''}',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return (host: host, status: null);
    }
    await _checkHostUpdateResponse(res, 'GET $kHostUpdatePath');
    return (host: host, status: _parseHostUpdateStatus(res.text));
  }

  /// 会话解析完后取所连 host 的身份；[onlyHost] 非 null 且不是这台时抛
  /// [HostUpdateOtherHost]。必须紧跟 [_ensureResolved]、中间不隔 await：之后建的
  /// 请求用的就是这一刻的 [_channel]。
  String _hostUpdateSessionHost(String? onlyHost) {
    final String host = _activeHostIdentity!;
    if (onlyHost != null && onlyHost != host) {
      throw HostUpdateOtherHost(expected: onlyHost, actual: host);
    }
    return host;
  }

  /// 让 host 开始更新自己（反馈 Pp8XPyve0N）。[nonce] 取自刚拿到的
  /// [getRemoteHostUpdateStatus] 响应，单次有效。[onlyHost] 同
  /// [getRemoteHostUpdateStatus]：用户确认的是那台 host 的更新，会话换到了另一台就
  /// 不发请求。
  Future<HostUpdateStatus> triggerRemoteHostUpdate({
    required SyncRepository repo,
    required String nonce,
    String? onlyHost,
  }) async {
    await _reloadSessionFrom(repo);
    await _ensureResolved();
    _hostUpdateSessionHost(onlyHost);
    final _HostRequest req = _request('POST', '$_apiBase$kHostUpdatePath');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(<String, String>{'nonce': nonce})));
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      throw const HostUpdateRejected(
        HostUpdateDenial.unsupported,
        statusCode: 404,
      );
    }
    await _checkHostUpdateResponse(res, 'POST $kHostUpdatePath');
    return _parseHostUpdateStatus(res.text);
  }

  /// 错误响应：带 `{"error": code}` 的是 host 的明确拒绝 → [HostUpdateRejected]；
  /// 其余（401 配对失效等）交给统一的 [WebDavOps.checkStatus]。
  Future<void> _checkHostUpdateResponse(_HostReply res, String label) async {
    if (res.statusCode < 400) return;
    final SyncErrorBody? body = res.errorBody;
    final HostUpdateDenial? denial = parseHostUpdateDenialBody(
      body?.reason ?? '',
    );
    if (denial != null) {
      throw HostUpdateRejected(denial, statusCode: res.statusCode);
    }
    _checkStatus(res.statusCode, label, serverReason: body);
  }

  HostUpdateStatus _parseHostUpdateStatus(String body) {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('Invalid host update response');
    }
    return HostUpdateStatus.fromJson(decoded.cast<String, Object?>());
  }

  /// TODO-1235（TODO-961 回归）：把对端封面拉成字节，复用互联其余流量同一条钉扎
  /// 通路——[InterconnectHostChannel] 对 https 用 pinned client（证书指纹相等才接受自签），
  /// 对明文 http 用 app client，并补 Basic auth。[coverUrl] 由 host
  /// 依 client 实际请求地址回填（scheme/host 与已解析地址一致），故指纹钉扎匹配。
  /// 非 2xx / 握手失败 / 网络异常抛出，由 [RemoteCoverImage] 转占位图。
  /// 磁盘封面缓存命名空间 = 当前对端的**配对凭据**哈希：换 IP 不变（同一对端、
  /// 封面没变，不重下，BUG-847）；换对端 / 重新配对（token 必换）→ 新命名空间，
  /// 上一台对端的同名条目封面不再串味。未解析会话时回退全局 token。
  @override
  String get coverCacheNamespace {
    final String identity = _activeToken ?? _token ?? '';
    return 'ic${identity.hashCode.toRadixString(16)}';
  }

  @override
  Future<Uint8List> fetchRemoteCover(String coverUrl) async {
    await _ensureResolved();
    final _HostRequest req = _request('GET', coverUrl);
    final _HostReply res = await _send(req);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SyncBackendError('GET cover -> ${res.statusCode}');
    }
    // BUG-1567：封面字节读取同样封顶——header 到了但 body 停摆时不再永久悬挂。
    return res.bodyBytes;
  }

  /// 列出对端 host 当前实时词典清单（直打 `/api/library/dictionaries`）。
  Future<List<RemoteDictionaryInfo>> listRemoteDictionaries() =>
      _listRemote('/api/library/dictionaries', RemoteDictionaryInfo.fromJson);

  /// 从对端 host 下载名为 [name] 的词典包到 [destination] 文件。
  Future<void> getRemoteDictionary(
    String name,
    File destination, {
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    await downloadContentFile(
      fileId: '$_apiBase/api/library/dictionaries/${Uri.encodeComponent(name)}',
      destination: destination,
      onProgress: onProgress,
    );
  }

  /// 把本地 [file]（.fushidict 包）推送到对端 host，导入名为 [name] 的词典。
  Future<void> putRemoteDictionary(
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/dictionaries/${Uri.encodeComponent(name)}',
    );
    final int length = await file.length();
    req.setHeader('Content-Type', 'application/octet-stream');
    req.setHeader('Content-Length', '$length');
    int sent = 0;
    req.addStream(
      file.openRead().map((List<int> chunk) {
        sent += chunk.length;
        onProgress?.call(length > 0 ? sent / length : 0, sent);
        return chunk;
      }),
    );
    final _HostReply res = await _sendUnbounded(req);
    _checkStatus(res.statusCode, 'PUT /api/library/dictionaries/$name');
  }

  /// 通知对端 host 删除名为 [name] 的词典。
  Future<void> deleteRemoteDictionary(String name) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'DELETE',
      '$_apiBase/api/library/dictionaries/${Uri.encodeComponent(name)}',
    );
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'DELETE /api/library/dictionaries/$name');
  }
}
