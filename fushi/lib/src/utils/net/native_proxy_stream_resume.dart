/// `AppNativeProxy` 的透明断点续传与 302 回源续签纯逻辑辅助。
///
/// 为什么放在本地中继（而非只靠 libmpv 或播放页重载）：
///  1. 五端 libmpv 全部 HTTP(S) 媒体流都经 `AppNativeProxy` 出站；
///  2. Windows 随包 libmpv 走 `libcurl`（上游挂死不重连、遇单次 502/403 直接报 EOF），
///     其它端走 FFmpeg `http.c`（302 后改写 `location` 为直链，签名过期回 403/410 不会
///     回源重取 302）；
///  3. UHD 高码率直连或 Emby 302 CDN（如 `v1.uhdnow.com`、各类网盘/反代服）在播到
///     半途切断 TCP 或签名过期时，在中继内直接用 `Range: bytes=<已转发>-` 续接进同一条
///     HTTP 响应流里（必要时回源重取新 302），几百毫秒完成——远快于排空 libmpv 的
///     10~30 s demuxer 缓存，播放器完全无感、不卡顿、不重开文件、不弹任何提示。
library;

import 'dart:io';

/// 解析 HTTP `Content-Range: bytes <start>-<end>/<total>`（只接受总长已知且范围合法的形态）。
final class ParsedContentRange {
  const ParsedContentRange({
    required this.start,
    required this.end,
    required this.total,
  });

  final int start;
  final int end;
  final int total;

  /// 该区间覆盖的字节数。
  int get length => end - start + 1;

  static final RegExp _pattern = RegExp(
    r'^\s*bytes\s+(\d+)-(\d+)/(\d+)\s*$',
    caseSensitive: false,
  );

  /// 合法返回解析结果；总长未知（`/*`）、不可满足（`*/N`）或越界返回 null。
  static ParsedContentRange? tryParse(String? header) {
    if (header == null) return null;
    final RegExpMatch? m = _pattern.firstMatch(header);
    if (m == null) return null;
    final int? start = int.tryParse(m.group(1)!);
    final int? end = int.tryParse(m.group(2)!);
    final int? total = int.tryParse(m.group(3)!);
    if (start == null || end == null || total == null) return null;
    if (start < 0 || end < start || end >= total) return null;
    return ParsedContentRange(start: start, end: end, total: total);
  }
}

/// 一条已开始向下游转发、支持中继内透明 `Range` 续传的媒体响应契约。
///
/// 只有字节边界与总长完全明确（206 带完整 `Content-Range`，或 200 带已知 `Content-Length`
/// 且服务端未声明 `Accept-Ranges: none`）的 GET 响应才建此对象；实时直播 / chunked /
/// 改写过正文的 HLS 播放列表与图片伪装分片一律不走续传。
final class ResumableStreamSpec {
  const ResumableStreamSpec({
    required this.startOffset,
    required this.expectedLength,
    required this.totalLength,
    required this.openEnded,
    this.etag,
    this.lastModified,
  });

  /// 本次下游响应对应的实体起始字节偏移。
  final int startOffset;

  /// 本次下游响应承诺交付给 native 的总字节数（对应已发出的 `Content-Length`）。
  final int expectedLength;

  /// 上游完整文件的字节总数（用于续传响应的一致性校验）。
  final int totalLength;

  /// 原请求是否为开区间（`bytes=S-` 或无 `Range`）且覆盖到文件尾。
  final bool openEnded;

  /// 初始响应的 `ETag`（去首尾空白），同端点续传时核对文件未变。
  final String? etag;

  /// 初始响应的 `Last-Modified`（无 `ETag` 时的备选一致性核对）。
  final String? lastModified;

  /// 本次下游响应覆盖的最后一个字节偏移（闭区间）。
  int get expectedEnd => startOffset + expectedLength - 1;

  /// 根据初始请求与响应头判定是否可安全续传；不可续传返回 null。
  static ResumableStreamSpec? fromResponse({
    required String method,
    required String? requestRangeHeader,
    required int statusCode,
    required int contentLength,
    required String? contentRangeHeader,
    required String? acceptRangesHeader,
    required String? etag,
    required String? lastModified,
  }) {
    if (method != 'GET') return null;
    final String? cleanEtag = _trimOrNull(etag);
    final String? cleanLastMod = _trimOrNull(lastModified);
    if (statusCode == HttpStatus.partialContent) {
      final ParsedContentRange? parsed = ParsedContentRange.tryParse(
        contentRangeHeader,
      );
      if (parsed == null) return null;
      if (contentLength >= 0 && contentLength != parsed.length) return null;
      final bool openEnded =
          _isOpenEndedRangeRequest(requestRangeHeader) &&
          parsed.end + 1 == parsed.total;
      return ResumableStreamSpec(
        startOffset: parsed.start,
        expectedLength: parsed.length,
        totalLength: parsed.total,
        openEnded: openEnded,
        etag: cleanEtag,
        lastModified: cleanLastMod,
      );
    }
    if (statusCode == HttpStatus.ok && contentLength > 0) {
      if (acceptRangesHeader != null &&
          acceptRangesHeader.trim().toLowerCase() == 'none') {
        return null;
      }
      return ResumableStreamSpec(
        startOffset: 0,
        expectedLength: contentLength,
        totalLength: contentLength,
        openEnded: true,
        etag: cleanEtag,
        lastModified: cleanLastMod,
      );
    }
    return null;
  }

  /// 已成功转发 [forwardedBytes] 字节后，下一次续传请求的起始字节偏移。
  int nextOffset(int forwardedBytes) => startOffset + forwardedBytes;

  /// 距离本响应承诺总长还差多少字节。
  int remainingBytes(int forwardedBytes) => expectedLength - forwardedBytes;

  /// 构造从 [forwardedBytes] 处续传的 `Range` 请求头。
  String nextRangeHeader(int forwardedBytes) {
    final int nextStart = nextOffset(forwardedBytes);
    return openEnded ? 'bytes=$nextStart-' : 'bytes=$nextStart-$expectedEnd';
  }

  /// 校验续传上游响应是否与正在进行的流逐字节兼容。
  ///
  /// 严格要求：
  ///  - 必须为 `206 Partial Content`（绝不把 200 从 0 拼进半截流里导致花屏/损坏）；
  ///  - `Content-Range` 起点精确等于 [expectedStart]，且文件总长等于 [totalLength]；
  ///  - 同端点（host/path 未经 302 切换 CDN 节点）时，若两边均带 `ETag`（或均无 `ETag`
  ///    而带 `Last-Modified`），必须一致。
  ///
  /// 校验通过返回本次上游 206 实际覆盖的字节数（允许 CDN 单次返回更小的子区间，外层
  /// 写完再自动续下一段，同时按 [remainingBytes] 封顶绝不超写）；不通过返回 null。
  int? validateResumedResponse({
    required int statusCode,
    required String? contentRangeHeader,
    required String? etag,
    required String? lastModified,
    required int expectedStart,
    required bool sameTargetEndpoint,
  }) {
    if (statusCode != HttpStatus.partialContent) return null;
    final ParsedContentRange? parsed = ParsedContentRange.tryParse(
      contentRangeHeader,
    );
    if (parsed == null) return null;
    if (parsed.start != expectedStart || parsed.total != totalLength) {
      return null;
    }
    if (sameTargetEndpoint) {
      final String? gotEtag = _trimOrNull(etag);
      if (this.etag != null && gotEtag != null && this.etag != gotEtag) {
        return null;
      }
      if (this.etag == null) {
        final String? gotLastMod = _trimOrNull(lastModified);
        if (this.lastModified != null &&
            gotLastMod != null &&
            this.lastModified != gotLastMod) {
          return null;
        }
      }
    }
    return parsed.length;
  }

  static bool _isOpenEndedRangeRequest(String? header) {
    if (header == null) return true;
    final String compact = header.replaceAll(' ', '').toLowerCase();
    return RegExp(r'^bytes=\d+-$').hasMatch(compact);
  }

  static String? _trimOrNull(String? value) {
    if (value == null) return null;
    final String trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

/// 一条 3xx 重定向链的原始入口记录（如 Emby `/Videos/{id}/stream?static=true&...`）。
///
/// 当重定向后的时效性 CDN 链接（如 `v1-vod1.uhdnow.com?sign=...`）在中途断流或后续
/// seek 时过期（401 / 403 / 404 / 410）时，中继据此回源重新取最新 302 目标。
final class RedirectOriginEntry {
  RedirectOriginEntry({
    required this.originUri,
    required this.originHeaders,
    this.refreshedTargetUri,
  });

  /// 重定向链最源头的真实上游地址（已按策略升级为 https 或原明文 http）。
  final Uri originUri;

  /// 当初发往 [originUri] 时的安全透传请求头快照（不含 hop-by-hop 与 Range）。
  final Map<String, List<String>> originHeaders;

  /// 最近一次回源续签拿到的最新目标地址；后续对旧链接的 Range 请求可优先走它。
  Uri? refreshedTargetUri;
}

/// 有界 LRU 的 3xx 重定向源地址追踪表。
///
/// 多跳重定向（`A -> B -> C`）自动折叠：`C` 直接关联 `A` 的 [RedirectOriginEntry]，
/// 回源续签始终从链头重新拿新鲜直链。
final class RedirectOriginTable {
  RedirectOriginTable({this.maxEntries = 64});

  final int maxEntries;
  final Map<String, RedirectOriginEntry> _entries =
      <String, RedirectOriginEntry>{};

  /// 记录一次 `fromUri -> toUri` 的重定向关系。
  void record({
    required Uri fromUri,
    required Uri toUri,
    required Map<String, List<String>> fromHeaders,
  }) {
    final String fromKey = canonicalHttpUriKey(fromUri);
    final String toKey = canonicalHttpUriKey(toUri);
    if (fromKey == toKey) return;
    final RedirectOriginEntry entry =
        _entries[fromKey] ??
        RedirectOriginEntry(
          originUri: fromUri,
          originHeaders: _cloneHeaders(fromHeaders),
        );
    _put(toKey, entry);
  }

  /// 查询 [targetUri] 对应的重定向源记录（命中时刷新 LRU 位置）。
  RedirectOriginEntry? lookup(Uri targetUri) {
    final String key = canonicalHttpUriKey(targetUri);
    final RedirectOriginEntry? entry = _entries.remove(key);
    if (entry == null) return null;
    _entries[key] = entry;
    return entry;
  }

  /// 回源拿到了更新的重定向目标 [freshTargetUri]：更新记录并一并索引新目标。
  void noteRefreshed(RedirectOriginEntry entry, Uri freshTargetUri) {
    entry.refreshedTargetUri = freshTargetUri;
    final String freshKey = canonicalHttpUriKey(freshTargetUri);
    if (freshKey != canonicalHttpUriKey(entry.originUri)) {
      _put(freshKey, entry);
    }
  }

  void clear() => _entries.clear();

  void _put(String key, RedirectOriginEntry entry) {
    _entries.remove(key);
    _entries[key] = entry;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  static Map<String, List<String>> _cloneHeaders(
    Map<String, List<String>> headers,
  ) => <String, List<String>>{
    for (final MapEntry<String, List<String>> e in headers.entries)
      e.key: List<String>.of(e.value),
  };
}

/// 归一化 HTTP(S) URI 的索引键：显式补齐默认端口，使 `https://h/a` 与 `https://h:443/a`
/// 映射到同一槽位。
String canonicalHttpUriKey(Uri uri) {
  final String scheme = uri.scheme.toLowerCase();
  final String host = uri.host.toLowerCase();
  final int port = effectiveHttpPort(uri);
  final String path = uri.path.isEmpty ? '/' : uri.path;
  final String query = uri.hasQuery ? '?${uri.query}' : '';
  return '$scheme://$host:$port$path$query';
}

/// URI 的有效端口（隐含端口按 scheme 补 80 / 443）。
int effectiveHttpPort(Uri uri) {
  if (uri.hasPort) return uri.port;
  return uri.isScheme('https') ? 443 : 80;
}

/// 判断两个 HTTP(S) URI 是否同源（scheme + host + 有效端口完全一致）。
bool sameHttpOrigin(Uri a, Uri b) =>
    a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
    a.host.toLowerCase() == b.host.toLowerCase() &&
    effectiveHttpPort(a) == effectiveHttpPort(b);

/// 两个 URL 是否指向同一个资源端点（不比较 query 里的签名参数）。
bool sameHttpEndpoint(Uri a, Uri b) => sameHttpOrigin(a, b) && a.path == b.path;

/// 是否属于 3xx 重定向状态码。
bool isHttpRedirectStatus(int statusCode) =>
    statusCode == HttpStatus.movedPermanently ||
    statusCode == HttpStatus.found ||
    statusCode == HttpStatus.seeOther ||
    statusCode == HttpStatus.temporaryRedirect ||
    statusCode == HttpStatus.permanentRedirect;

/// 重定向后的 CDN 链接返回这些状态码时，大概率是时效签名过期 / 被收回，值得回源重取 302。
bool shouldReResolveRedirectStatus(int statusCode) =>
    statusCode == HttpStatus.unauthorized ||
    statusCode == HttpStatus.forbidden ||
    statusCode == HttpStatus.notFound ||
    statusCode == HttpStatus.gone;

/// 是否属于「复用了被服务端关闭的 keep-alive 连接」引发的头前异常。
///
/// 这类异常只发生在连接池里躺着的旧 socket 上；头前立刻用新连接重发一次幂等 GET/HEAD
/// 即可消除，不会掩盖 `SocketException`（端口不可达 / 拒连）或证书错误。
bool isStalePooledConnectionError(Object error) {
  if (error is! HttpException) return false;
  final String msg = error.message.toLowerCase();
  return msg.contains('connection closed before full header') ||
      msg.contains('connection closed while receiving data');
}

/// 跨源重定向时不得泄漏给第三方 CDN 的凭据头。
const Set<String> _kCrossOriginSensitiveHeaders = <String>{
  'authorization',
  'cookie',
  'proxy-authorization',
};

/// 续传 / 回源重放时不沿用原始请求的值（由本次重放按断点或协议重新填写）。
const Set<String> _kNonReplayRequestHeaders = <String>{
  'host',
  'connection',
  'proxy-connection',
  'proxy-authorization',
  'proxy-authenticate',
  'keep-alive',
  'transfer-encoding',
  'te',
  'trailer',
  'upgrade',
  'content-length',
  'accept-encoding',
  'range',
  'if-range',
  'if-match',
  'if-none-match',
  'if-modified-since',
  'if-unmodified-since',
};

/// 从原始请求头中提取可安全用于续传 / 回源重放的基础头集合（保留 `User-Agent` /
/// `Referer` 等，剥离 hop-by-hop 与 Range / 条件头）。
Map<String, List<String>> captureReplayBaseHeaders(HttpHeaders source) {
  final Set<String> excluded = <String>{
    ..._kNonReplayRequestHeaders,
    ...?source
        .value('connection')
        ?.split(',')
        .map((String v) => v.trim().toLowerCase()),
  };
  final Map<String, List<String>> out = <String, List<String>>{};
  source.forEach((String name, List<String> values) {
    final String lower = name.toLowerCase();
    if (!excluded.contains(lower)) {
      out[name] = List<String>.of(values);
    }
  });
  return out;
}

/// 把 [baseHeaders] 写入续传或回源请求头：跨源时自动剥离 `Authorization` / `Cookie`，
/// 并显式设置 `Accept-Encoding: identity` 与可选的 [rangeHeader]。
void applyReplayHeaders(
  Map<String, List<String>> baseHeaders,
  HttpHeaders destination, {
  required Uri fromOrigin,
  required Uri toTarget,
  String? rangeHeader,
}) {
  final bool crossOrigin = !sameHttpOrigin(fromOrigin, toTarget);
  for (final MapEntry<String, List<String>> e in baseHeaders.entries) {
    final String lower = e.key.toLowerCase();
    if (crossOrigin && _kCrossOriginSensitiveHeaders.contains(lower)) {
      continue;
    }
    destination.set(e.key, e.value);
  }
  destination.set(HttpHeaders.acceptEncodingHeader, 'identity');
  if (rangeHeader != null) {
    destination.set(HttpHeaders.rangeHeader, rangeHeader);
  }
}
