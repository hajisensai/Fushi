part of '../interconnect_sync_backend.dart';

/// 书与漫画端点：书库清单、书包、互联漫画源、书进度。
///
/// 这里只有端点代码：建请求、读应答、解析。会话（选哪台 host）、凭据、钉扎、超时与
/// 换地址都在 [_InterconnectSession] 的请求漏斗里，经 `InterconnectHostChannel` 出去。
mixin _BookEndpoints on _InterconnectSession implements RemoteBookClient {
  // ── Live books (interconnect-only) ────────────────────────────────
  // 与 live dictionaries 对称：直打 /api/library/books，不经 WebDAV 暂存。

  /// 互联（局域网对端设备）：书架远端分区用「互联 / 对端设备」文案。
  @override
  RemoteBookSourceKind get remoteSourceKind =>
      RemoteBookSourceKind.interconnect;

  /// Keep the book catalogue and any recovery download on the same peer.
  Future<T> withLiveBookSourcePin<T>(
    InterconnectHostPin pin,
    Future<T> Function() body,
  ) => _pinned(pin, body);

  /// 列出对端 host 当前书库清单（直打 `/api/library/books`）。
  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() =>
      _listRemote('/api/library/books', RemoteBookInfo.fromJson);

  /// 从对端 host 下载书名为 [title] 的书包（EPUB / 漫画包 / PDF 原件，内容即真相）
  /// 到 [destination] 文件。
  @override
  Future<void> getRemoteBook(
    String title,
    File destination, {
    void Function(double progress)? onProgress,
  }) async {
    await _resolvedForLive();
    await downloadContentFile(
      fileId: '$_apiBase/api/library/books/${Uri.encodeComponent(title)}',
      destination: destination,
      onProgress: syncTransferFractionOnly(onProgress),
    );
  }

  /// 把本地 [file]（.epub）推送到对端 host，导入书名为 [title] 的书。
  ///
  /// [displayTitle] / [displayTitleAt] 是本机用户给这本书改的名字及其 LWW 毫秒戳
  /// （BUG-1503）。body 是**裸 .epub 字节流**，没有 sidecar 也没有 multipart，所以
  /// 元数据走自定义 header —— 与本类视频推送的 [kVideoTitleHeader] 同一套先例
  /// （header 只收 ASCII，日文书名必须 [Uri.encodeComponent]）。
  ///
  /// additive：没改过名就一个 header 都不发，旧 host 对未知 header 一律静默忽略
  /// （`_serveAssetPackage` 的 PUT 分支从头到尾只读 body），所以对旧 host 零影响、
  /// 不需要任何版本协商。
  ///
  /// [presentSinceAt]：本机开始拥有这本书的时刻（`localAddedAt`），经
  /// [kPeerPushPresentSinceHeader] 交 host 的删除墓碑闸门裁决（反馈 Et3pmRzo0k）；
  /// host 否决时回 409，这里照常经 [WebDavOps.checkStatus] 抛给调用方记错误。
  Future<void> putRemoteBook(
    String title,
    File file, {
    String? displayTitle,
    int displayTitleAt = 0,
    int? presentSinceAt,
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/books/${Uri.encodeComponent(title)}',
    );
    final int length = await file.length();
    req.setHeader('Content-Type', 'application/epub+zip');
    req.setHeader('Content-Length', '$length');
    _setPresentSinceHeader(req, presentSinceAt);
    if (displayTitle != null &&
        displayTitle.isNotEmpty &&
        displayTitle != title) {
      setInterconnectHeaderIn(
        req.headers,
        kBookDisplayTitleHeader,
        Uri.encodeComponent(displayTitle),
      );
      if (displayTitleAt > 0) {
        setInterconnectHeaderIn(
          req.headers,
          kBookDisplayTitleAtHeader,
          '$displayTitleAt',
        );
      }
    }
    int sent = 0;
    req.addStream(
      file.openRead().map((List<int> chunk) {
        sent += chunk.length;
        onProgress?.call(length > 0 ? sent / length : 0, sent);
        return chunk;
      }),
    );
    final _HostReply res = await _sendUnbounded(req);
    _checkStatus(res.statusCode, 'PUT /api/library/books/$title');
  }

  // ── 互联漫画源（按页在线阅读）────────────────────────────────────────
  // 与上面的 books 通道**并存不重叠**：那条搬的是整卷 zip（「把这本搬过来」），
  // 这条搬的是页（「我在你那儿翻页」）。作品清单**不新开端点**——漫画本来就在
  // `/api/library/books` 里带 `format=='manga'` + `hasMangaContent` 出现。

  /// 对端漫画 [bookKey] 的页表。
  ///
  /// 老 host（没有 `/api/library/manga/**`）与关掉库服务的 host 都返回 404，这里
  /// 统一抛 [MangaInterconnectUnsupported]，由源页翻译成「对端 Fushi 版本过低」，
  /// 而不是退化成一本没有页的空章节让阅读器对着空白转圈。
  Future<RemoteMangaManifest> remoteMangaManifest(String bookKey) =>
      _fetchMangaManifest(
        '/api/library/manga/${Uri.encodeComponent(bookKey)}/manifest',
      );

  /// 对端章节式在线漫画 [bookKey] 中目录摘要 [chapterDigest] 那一章的页表
  /// （BUG-2474）。老 host / 该章对端没下载 → 404 → [MangaInterconnectUnsupported]
  /// 由调用方按阶段分类。
  Future<RemoteMangaManifest> remoteMangaChapterManifest(
    String bookKey,
    String chapterDigest,
  ) => _fetchMangaManifest(
    '/api/library/manga/${Uri.encodeComponent(bookKey)}'
    '/chapters/$chapterDigest/manifest',
  );

  Future<RemoteMangaManifest> _fetchMangaManifest(String path) async {
    await _ensureResolved();
    final _HostRequest req = _request('GET', '$_apiBase$path');
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      throw const MangaInterconnectUnsupported();
    }
    if (res.statusCode >= 400) {
      _checkStatus(res.statusCode, 'GET $path', serverReason: res.errorBody);
    }
    final String body = res.text;
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('Invalid manga manifest response');
    }
    return RemoteMangaManifest.fromJson(decoded.cast<String, Object?>());
  }

  /// 取对端漫画 [bookKey] 第 [index] 页（0 基）的页图字节。
  ///
  /// 走 [requestTimeout] 封顶而不是大文件那套 stall 超时：一页图是几百 KB 量级，
  /// 且阅读器等着它渲染——挂住不如尽早失败让上层重试。
  ///
  /// [expectedKeyDigest]（`remoteMangaPageKeyDigest(RemoteMangaPageInfo.key)`）非
  /// null 时随请求带给 host 核对（HBK-AUDIT-205）：host 此刻这一页已不是它，回 409，
  /// 这里抛 [MangaPageChanged]。
  Future<Uint8List> fetchRemoteMangaPage(
    String bookKey,
    int index, {
    String? expectedKeyDigest,
  }) => _fetchMangaPageBytes(
    '/api/library/manga/${Uri.encodeComponent(bookKey)}/pages/$index',
    expectedKeyDigest,
  );

  /// 章节式在线漫画的页图（BUG-2474），判据同 [fetchRemoteMangaPage]。
  Future<Uint8List> fetchRemoteMangaChapterPage(
    String bookKey,
    String chapterDigest,
    int index, {
    String? expectedKeyDigest,
  }) => _fetchMangaPageBytes(
    '/api/library/manga/${Uri.encodeComponent(bookKey)}'
    '/chapters/$chapterDigest/pages/$index',
    expectedKeyDigest,
  );

  Future<Uint8List> _fetchMangaPageBytes(
    String path,
    String? expectedKeyDigest,
  ) async {
    await _ensureResolved();
    final String query = expectedKeyDigest == null
        ? ''
        : '?$kMangaPageKeyQuery=${Uri.encodeQueryComponent(expectedKeyDigest)}';
    final _HostRequest req = _request('GET', '$_apiBase$path$query');
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      throw const MangaInterconnectUnsupported();
    }
    if (res.statusCode == 409) {
      throw MangaPageChanged('GET $path -> 409: ${res.errorBody}');
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SyncBackendError('GET $path -> ${res.statusCode}');
    }
    return res.bodyBytes;
  }

  /// 通知对端 host 删除书名为 [title] 的书。
  Future<void> deleteRemoteBook(String title) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'DELETE',
      '$_apiBase/api/library/books/${Uri.encodeComponent(title)}',
    );
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'DELETE /api/library/books/$title');
    remoteLibraryMutationRevision.value++;
  }

  /// 已配对 host **此刻**能不能连上（反馈 R8duEiqRuy：远端删除只在对端在线、可达时
  /// 提供，所有者 2026-10-31 拍板）。
  ///
  /// 不信上一次「已解析」的会话：对端可能在会话解析之后才掉线 / 睡眠 / 换网，旧会话
  /// 要等下一次真实请求失败才会被 [WebDavOps.onConnectivityError] 置脏。所以会话已
  /// 解析时先**原地复核**已选地址（与选路同一个逐候选探测 [probeFushiCandidate]，
  /// 真发一次带凭据的请求）：答得上就是可达，会话原封不动——随后那次删除请求打到的
  /// 正是这台 host。
  ///
  /// 复核期间**不**把会话置脏：菜单每打开一次都探一次，置脏会让探测窗口里并发的
  /// 每个请求（正在跑的同步 / 下载的下一个分片）各自重跑一遍全候选选路，选路结果
  /// 一换（同一台 host 的局域网 / 公网地址谁先应答）还会重建连接句柄、清目录缓存。
  /// 只有已选地址确实答不上（或凭据被拒）才置脏，走与所有网络操作相同的选路
  /// （[_ensureResolved]：组内并发 ping、核对 hostId、按候选凭据探测）换到别的地址
  /// 或判离线。
  Future<RemoteSourceReachability> probeHostReachability() async {
    final FushiClientUrl? active = _sessionResolved ? _activeCandidate : null;
    if (active != null) {
      bool alive;
      try {
        alive = await probeFushiCandidate(active, _token ?? '', _probe);
      } on SyncAuthError {
        // 这台拒了已选地址的凭据：交给下面的全候选选路判定（别的地址可能带着
        // 另一份有效凭据；全被拒时它抛 SyncAuthError → credentialRejected）。
        alive = false;
      }
      if (alive) return RemoteSourceReachability.reachable;
      // 复核期间会话可能已被别的操作换到了另一个地址：那份新会话不归这次探测作废。
      if (_sessionResolved && identical(_activeCandidate, active)) {
        _sessionResolved = false;
      }
    }
    try {
      await _ensureResolved();
      return RemoteSourceReachability.reachable;
    } on SyncAuthError {
      return RemoteSourceReachability.credentialRejected;
    } on SyncBackendError {
      // 含 [SyncPeerUnreachableError]：所有候选地址都探不到。
      return RemoteSourceReachability.unreachable;
    }
  }

  /// 读 host 端书 [bookKey] 的阅读进度（TODO-767）。host 返回 404（该书无记录）或
  /// 网络异常时返回 [RemoteBookProgress.empty]，让调用方退回本地 `reader_positions`
  /// （离线 / 旧 host 无端点不致崩溃）。
  @override
  Future<RemoteBookProgress> remoteBookProgress(String bookKey) async {
    await _resolvedForLive();
    final _HostRequest req = _request(
      'GET',
      '$_apiBase/api/library/books/${Uri.encodeComponent(bookKey)}/progress',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return RemoteBookProgress.empty;
    }
    _checkStatus(res.statusCode, 'GET /api/library/books/$bookKey/progress');
    _noteLiveWriteSupport(res);
    final String body = res.text;
    final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
    return RemoteBookProgress.fromJson(json.cast<String, Object?>());
  }

  /// 向 host 上报书 [bookKey] 的本端阅读进度（TODO-767）。host 端取较新时间戳决定
  /// 是否覆盖（落 host 自己的 reader_positions）。
  @override
  Future<void> putRemoteBookProgress(
    String bookKey,
    RemoteBookProgress progress,
  ) async {
    await _resolvedForLive();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/books/${Uri.encodeComponent(bookKey)}/progress',
    );
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(progress.toJson())));
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'PUT /api/library/books/$bookKey/progress');
  }

  /// host 全部书的阅读进度一次取齐（`GET` [kBookProgressBatchPath]，反馈
  /// kM-Gb_Xnu-）：bookKey → 进度，没有进度的书不在表里（= [RemoteBookProgress.empty]，
  /// 与逐本 [remoteBookProgress] 同口径）。
  ///
  /// 老 host 没有这个端点（落进 WebDAV 文件分支回 404 / 405）→ 返回 null，调用方
  /// 回落逐本 GET。其它失败（网络、鉴权、5xx）照常抛，不降级成「全都没进度」——那会
  /// 让本轮把每本书都当成 host 无记录来判。
  Future<Map<String, RemoteBookProgress>?> remoteBookProgressSnapshot() async {
    await _resolvedForLive();
    final _HostRequest req = _request(
      'GET',
      '$_apiBase$kBookProgressBatchPath',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404 || res.statusCode == 405) {
      return null;
    }
    if (res.statusCode >= 400) {
      _checkStatus(
        res.statusCode,
        'GET $kBookProgressBatchPath',
        serverReason: res.errorBody,
      );
    }
    _noteLiveWriteSupport(res);
    final Object? decoded = jsonDecode(res.text);
    if (decoded is! Map) {
      throw FormatException(
        'GET $kBookProgressBatchPath: expected a JSON object',
      );
    }
    return <String, RemoteBookProgress>{
      for (final MapEntry<dynamic, dynamic> e in decoded.entries)
        if (e.value is Map)
          e.key.toString(): RemoteBookProgress.fromJson(
            (e.value as Map).cast<String, Object?>(),
          ),
    };
  }
}
