part of '../interconnect_sync_backend.dart';

/// 本地音频与有声书端点。
///
/// 这里只有端点代码：建请求、读应答、解析。会话（选哪台 host）、凭据、钉扎、超时与
/// 换地址都在 [_InterconnectSession] 的请求漏斗里，经 `InterconnectHostChannel` 出去。
mixin _AudioEndpoints on _InterconnectSession {
  // ── Live local audio (interconnect-only) ──────────────────────────
  // 与 live books 对称：直打 /api/library/localaudio，不经 WebDAV 暂存。

  /// 列出对端 host 当前本地音频来源清单（直打 `/api/library/localaudio`）。
  Future<List<RemoteLocalAudioInfo>> listRemoteLocalAudio() =>
      _listRemote('/api/library/localaudio', RemoteLocalAudioInfo.fromJson);

  /// 从对端 host 下载 [key] 指向的本地音频库到 [dest] 文件。[key] 用清单条目的
  /// `RemoteLocalAudioInfo.key`：新 host 给了内容身份就是 contentId，旧 host 是
  /// displayName。
  Future<void> getRemoteLocalAudio(
    String key,
    File dest, {
    SyncTransferProgress? onProgress,
  }) async {
    final String segment = await _titleSegment(key);
    await _ensureResolved();
    await downloadContentFile(
      fileId: '$_apiBase/api/library/localaudio/$segment',
      destination: dest,
      onProgress: onProgress,
    );
  }

  /// 把本地 [file] 推送到对端 host，导入 displayName 为 [displayName] 的本地音频来源。
  Future<void> putRemoteLocalAudio(
    String displayName,
    File file, {
    SyncTransferProgress? onProgress,
  }) async {
    final String segment = await _titleSegment(displayName);
    await _ensureResolved();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/localaudio/$segment',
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
    _checkReply(res, 'PUT /api/library/localaudio/$displayName');
  }

  /// 通知对端 host 删除内容身份为 [contentId] 的本地音频来源（HBK-AUDIT-022：
  /// 删除只认内容身份，host 不按显示名删）。
  Future<void> deleteRemoteLocalAudio(String contentId) async {
    final String segment = await _titleSegment(contentId);
    await _ensureResolved();
    final _HostRequest req = _request(
      'DELETE',
      '$_apiBase/api/library/localaudio/$segment',
    );
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'DELETE /api/library/localaudio/$contentId');
    remoteLibraryMutationRevision.value++;
  }

  // ── Live audiobooks (interconnect-only) ───────────────────────────
  // 与 live books 对称：直打 /api/library/audiobooks，不经 WebDAV 暂存。

  /// 列出对端 host 当前有声书清单（直打 `/api/library/audiobooks`）。
  Future<List<RemoteAudiobookInfo>> listRemoteAudiobooks() =>
      _listRemote('/api/library/audiobooks', RemoteAudiobookInfo.fromJson);

  /// 从对端 host 下载 bookKey 为 [bookKey] 的有声书到 [dest] 文件。
  ///
  /// [fresh]：用户显式「重新下载」——让 host 作废它 15 分钟导出缓存里的旧包
  /// （`?fresh=1`），否则 host 刚重新转录 / 换了字幕，拿到的仍是改之前打的包。
  /// 旧 host 不认这个参数，照旧回缓存包（最多旧 15 分钟）。
  Future<void> getRemoteAudiobook(
    String bookKey,
    File dest, {
    SyncTransferProgress? onProgress,
    bool fresh = false,
    Future<void>? cancelSignal,
  }) async {
    await _ensureResolved();
    await downloadContentFile(
      fileId:
          '$_apiBase/api/library/audiobooks/${LibraryItemAddress.plainSegment(bookKey)}'
          '${fresh ? '?fresh=1' : ''}',
      destination: dest,
      onProgress: onProgress,
      cancelSignal: cancelSignal,
    );
  }

  /// 问 host：[files] 里它那本有声书 [identity] 已有哪些（推增量包之前）。host 没有这本 →
  /// 空集。只对声明了 [HostCapability.audiobookPartialPackage] 的 host 用。
  Future<Set<AudiobookPackageFile>> checkRemoteAudiobookFiles(
    String identity,
    Iterable<AudiobookPackageFile> files,
  ) async {
    final _HostReply? res = await _postAudiobookFiles(
      identity,
      kAudiobookResourceCheckSegment,
      files,
    );
    if (res == null) return const <AudiobookPackageFile>{};
    return res.decodeObject(
      (Map<String, dynamic> json) => parseAudiobookPackageFiles(json['have']),
    );
  }

  /// 下载有声书 [identity] 的增量包到 [dest]：本机已有的 [have] 不必再传。返回 false = host
  /// 一个都用不上（或没有这本），什么也没下，调用方下整包。前提同
  /// [checkRemoteAudiobookFiles]。[cancelSignal] 同 [getRemoteAudiobook]，等 host 算哈希
  /// 的那几分钟也认。
  Future<bool> getRemoteAudiobookPartial(
    String identity,
    File dest, {
    required Iterable<AudiobookPackageFile> have,
    SyncTransferProgress? onProgress,
    Future<void>? cancelSignal,
  }) async {
    final _HostReply? res = await orRemoteDownloadCancelled(
      _postAudiobookFiles(identity, kAudiobookPartialPackageSegment, have),
      cancelSignal,
    );
    final String? id = res?.decodeObject(
      (Map<String, dynamic> json) => json['id'] as String?,
    );
    if (id == null) return false;
    await downloadContentFile(
      fileId:
          '$_apiBase/api/library/audiobooks/${LibraryItemAddress.plainSegment(identity)}'
          '/$kAudiobookPartialPackageSegment/${LibraryItemAddress.plainSegment(id)}',
      destination: dest,
      onProgress: onProgress,
      cancelSignal: cancelSignal,
    );
    return true;
  }

  /// 把一份文件清单发给有声书 [identity] 的 [segment] 端点；404 → null。host 可能要先把
  /// 整本书读一遍算哈希，等的时间与打包一样放宽。
  Future<_HostReply?> _postAudiobookFiles(
    String identity,
    String segment,
    Iterable<AudiobookPackageFile> files,
  ) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'POST',
      '$_apiBase/api/library/audiobooks/${LibraryItemAddress.plainSegment(identity)}'
          '/$segment',
    );
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'files': encodeAudiobookPackageFiles(files),
        }),
      ),
    );
    final _HostReply res = await _send(
      req,
      timeout: InterconnectSyncBackend.packageFirstByteTimeout,
    );
    if (res.statusCode == 404) return null;
    _checkReply(res, 'POST /api/library/audiobooks/$identity/$segment');
    return res;
  }

  /// 只下载有声书 [identity] 的**字幕侧**包（对齐文件 + 字幕 + cue，不含音频）到
  /// [dest]，供「只更新字幕」。旧 host 没有这条端点 → 404 抛 [SyncBackendError]，
  /// 调用方提示用户改走整本重下。
  Future<void> getRemoteAudiobookSubtitles(
    String identity,
    File dest, {
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    await downloadContentFile(
      fileId:
          '$_apiBase/api/library/audiobooks/'
          '${LibraryItemAddress.plainSegment(identity)}/subtitles',
      destination: dest,
      onProgress: onProgress,
    );
  }

  /// 把本地 [file] 推送到对端 host，导入 bookKey 为 [bookKey] 的有声书。
  /// [presentSinceAt] 同 [putRemoteBook]（删除墓碑闸门，反馈 Et3pmRzo0k）。
  ///
  /// [expected] 非 null 时作为前提发给 host（[kExpectedContentRevisionHeader]）。host 那本
  /// 正在播（423）、或已不是那一版（412）时返回 [AudiobookPushDeferred]：host 那份没动，
  /// 不是失败；[file] 是增量包而 host 缺了它指明的文件（424）时返回
  /// [AudiobookPushReuseMissing]；其余非成功应答照旧抛。
  Future<AudiobookPushResult> putRemoteAudiobook(
    String bookKey,
    File file, {
    int? presentSinceAt,
    AudiobookExpectedContent? expected,
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/audiobooks/${LibraryItemAddress.plainSegment(bookKey)}',
    );
    final int length = await file.length();
    req.setHeader('Content-Type', 'application/octet-stream');
    req.setHeader('Content-Length', '$length');
    _setPresentSinceHeader(req, presentSinceAt);
    if (expected != null) {
      setInterconnectHeaderIn(
        req.headers,
        kExpectedContentRevisionHeader,
        expected.toWire(),
      );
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
    if (res.statusCode == 423 || res.statusCode == 412) {
      return AudiobookPushDeferred(
        'PUT /api/library/audiobooks/$bookKey deferred: '
        'HTTP ${res.statusCode}',
      );
    }
    if (res.statusCode == kAudiobookReuseMissingStatus) {
      return const AudiobookPushReuseMissing();
    }
    _checkReply(res, 'PUT /api/library/audiobooks/$bookKey');
    final String? revision = res.header(kAssetContentRevisionHeader)?.trim();
    return AudiobookPushed(
      hostRevision: revision == null || revision.isEmpty ? null : revision,
    );
  }

  /// 通知对端 host 删除 bookKey 为 [bookKey] 的有声书。
  Future<void> deleteRemoteAudiobook(String bookKey) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'DELETE',
      '$_apiBase/api/library/audiobooks/${LibraryItemAddress.plainSegment(bookKey)}',
    );
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'DELETE /api/library/audiobooks/$bookKey');
    remoteLibraryMutationRevision.value++;
  }

  /// 读 host 端有声书 [bookKey] 的播放断点（BUG-471）。host 返回 404（有声书不存在）
  /// 或网络异常时返回 (0, 0)，让调用方退回本地 prefs（离线/旧 host 无端点不致崩溃）。
  Future<({int positionMs, int updatedAtMs})> remoteAudiobookPosition(
    String bookKey,
  ) async {
    await _resolvedForLive();
    final _HostRequest req = _request(
      'GET',
      '$_apiBase/api/library/audiobooks/${LibraryItemAddress.plainSegment(bookKey)}/position',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return (positionMs: 0, updatedAtMs: 0);
    }
    _checkStatus(
      res.statusCode,
      'GET /api/library/audiobooks/$bookKey/position',
    );
    _noteLiveWriteSupport(res);
    return res.decodeObject(
      (Map<String, dynamic> json) => (
        positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
        updatedAtMs: (json['positionUpdatedAtMs'] as num?)?.toInt() ?? 0,
      ),
    );
  }

  /// 向 host 上报有声书 [bookKey] 的本端播放断点（BUG-471）。host 端取较新时间戳决定
  /// 是否覆盖。旧 peer 无此端点经 checkStatus 抛错由调用方逐项容错降级。
  Future<void> putRemoteAudiobookPosition(
    String bookKey,
    int positionMs,
    int updatedAtMs,
  ) async {
    await _resolvedForLive();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/audiobooks/${LibraryItemAddress.plainSegment(bookKey)}/position',
    );
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'positionMs': positionMs,
          'positionUpdatedAtMs': updatedAtMs,
        }),
      ),
    );
    final _HostReply res = await _send(req);
    _checkStatus(
      res.statusCode,
      'PUT /api/library/audiobooks/$bookKey/position',
    );
  }

  /// 读 host 端有声书 [identity] 的调轴（互联完整支持批次）。404（旧 host 无端点 /
  /// 有声书不存在）返回 (0, 0)，与 [remoteAudiobookPosition] 同款降级。
  Future<({int delayMs, int updatedAtMs})> remoteAudiobookDelay(
    String identity,
  ) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'GET',
      '$_apiBase/api/library/audiobooks/${LibraryItemAddress.plainSegment(identity)}/delay',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return (delayMs: 0, updatedAtMs: 0);
    }
    _checkStatus(res.statusCode, 'GET /api/library/audiobooks/$identity/delay');
    return res.decodeObject(
      (Map<String, dynamic> json) => (
        delayMs: (json['delayMs'] as num?)?.toInt() ?? 0,
        updatedAtMs: (json['delayUpdatedAtMs'] as num?)?.toInt() ?? 0,
      ),
    );
  }

  /// 向 host 上报有声书 [identity] 的调轴。host「严格较新时间戳者胜」；旧 host 无
  /// 端点经 checkStatus 抛错由调用方 best-effort 容错。
  Future<void> putRemoteAudiobookDelay(
    String identity,
    int delayMs,
    int updatedAtMs,
  ) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/audiobooks/${LibraryItemAddress.plainSegment(identity)}/delay',
    );
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'delayMs': delayMs,
          'delayUpdatedAtMs': updatedAtMs,
        }),
      ),
    );
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'PUT /api/library/audiobooks/$identity/delay');
  }
}
