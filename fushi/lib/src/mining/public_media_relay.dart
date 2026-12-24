/// 替 ffmpeg 读一条**对端给的**媒体地址（`/api/mine` 的 `clipSourcePlayurlBody` 里挑出来的
/// 音轨）的一次性本机中继。
///
/// 地址由对端说了算，而 ffmpeg 自己解析域名、自己跟重定向，内容像播放列表时还会按里面写的
/// 地址继续请求——只在交给它之前检查一遍地址挡不住 DNS 重绑定、重定向和伪装成音轨的
/// 播放列表。所以 ffmpeg 只见 `http://127.0.0.1:<port>/<token>/audio.m4s`，字节由这里取：
///
/// * 每次建连（重定向的每一跳也是一次）都由 `public_net_guard.dart` 解析并核对地址，按核对过
///   的 IP 连；
/// * 从头读时先看开头是不是 ISO BMFF（DASH 音轨）：播放列表 / 拼接清单 / 别的格式一律不转交，
///   ffmpeg 就没有机会去打开里面写的地址；
/// * `Range` 原样转发，ffmpeg 照旧只取要裁的那一小段，不把整条音轨下下来。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show fushiDebugPrint;
import 'package:fushi_engine/utils/net/app_http.dart' show createAppHttpClient;
import 'package:fushi_engine/utils/net/public_net_guard.dart';

/// 打开一条中继（测试注入假件用）。
typedef PublicMediaRelayOpener =
    Future<PublicMediaRelay> Function(Uri target, Map<String, String> headers);

/// 一条媒体地址的一次性中继：用完必须 [close]（端口与在途连接随之释放）。
class PublicMediaRelay {
  PublicMediaRelay._(
    this._server,
    this._client,
    this._target,
    this._headers,
    this._token,
  );

  /// [target] 起中继；请求上游时带 [headers]。[target] 本身就是本机 / 内网 / 非 http(s)
  /// 地址时抛 [SocketException]；域名解析到内网的在建连时拒（ffmpeg 收到 502）。
  static Future<PublicMediaRelay> open(
    Uri target,
    Map<String, String> headers, {
    PublicNetHostResolver resolveHost = systemPublicNetLookup,
    PublicNetProxyDirective proxyDirective = appPublicNetProxyDirective,
  }) {
    if (!isPublicNetUrl(target)) {
      throw const SocketException('public net: refused non-public media');
    }
    final HttpClient client = createAppHttpClient();
    pinPublicNetConnections(
      client,
      resolveHost: resolveHost,
      proxyDirective: proxyDirective,
    );
    return openWithClient(client, target, headers);
  }

  /// 用现成的 [client] 起中继，不核对地址：只给测试接回环上的假上游用，生产走 [open]。
  static Future<PublicMediaRelay> openWithClient(
    HttpClient client,
    Uri target,
    Map<String, String> headers,
  ) async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final Random random = Random.secure();
    final PublicMediaRelay relay = PublicMediaRelay._(
      server,
      client,
      target,
      headers,
      base64Url.encode(List<int>.generate(18, (int _) => random.nextInt(256))),
    );
    server.listen((HttpRequest request) => unawaited(relay._serve(request)));
    return relay;
  }

  /// 每写出这么多字节等一次 flush：ffmpeg 不读时上游跟着暂停，不在内存里堆整条音轨
  /// （`HttpResponse.add` 自己没有背压）。
  static const int _flushBytes = 256 * 1024;

  static final RegExp _range = RegExp(r'^bytes=\d+-\d*$');

  final HttpServer _server;
  final HttpClient _client;
  final Uri _target;
  final Map<String, String> _headers;
  final String _token;

  /// 交给 ffmpeg 的本机地址。
  String get url =>
      'http://${InternetAddress.loopbackIPv4.address}:${_server.port}'
      '/$_token/audio.m4s';

  /// 收掉监听与在途连接。
  Future<void> close() async {
    _client.close(force: true);
    await _server.close(force: true);
  }

  Future<void> _serve(HttpRequest request) async {
    final HttpResponse response = request.response;
    try {
      final List<String> segments = request.uri.pathSegments;
      if (segments.isEmpty || segments.first != _token) {
        response.statusCode = HttpStatus.notFound;
      } else if (request.method != 'GET') {
        response.statusCode = HttpStatus.methodNotAllowed;
      } else {
        await _forward(request);
      }
      await response.close();
    } on Object catch (error) {
      // 细节只进本机日志：连不上内网地址与上游报错在 ffmpeg 那头都是同一个 502。
      fushiDebugPrint('[public-media-relay] $error');
      await _abort(response);
    }
  }

  Future<void> _forward(HttpRequest request) async {
    final HttpResponse response = request.response;
    final String? range = request.headers.value(HttpHeaders.rangeHeader);
    if (range != null && !_range.hasMatch(range)) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      return;
    }
    final HttpClientRequest outgoing = await _client.getUrl(_target);
    // UA 沿用 ffmpeg 的（CDN 按 UA 判定时与直连同一个结果）。
    final String? userAgent = request.headers.value(
      HttpHeaders.userAgentHeader,
    );
    if (userAgent != null) {
      outgoing.headers.set(HttpHeaders.userAgentHeader, userAgent);
    }
    _headers.forEach(outgoing.headers.set);
    if (range != null) outgoing.headers.set(HttpHeaders.rangeHeader, range);
    final HttpClientResponse upstream = await outgoing.close();
    if (upstream.statusCode != HttpStatus.ok &&
        upstream.statusCode != HttpStatus.partialContent) {
      await upstream.listen(null).cancel();
      response.statusCode = upstream.statusCode;
      return;
    }
    // 上游忽略 Range 回 200 时正文也是从头开始的。
    final bool fromStart =
        upstream.statusCode == HttpStatus.ok ||
        range == null ||
        range.startsWith('bytes=0-');
    bool headSent = false;
    void sendHead() {
      headSent = true;
      response
        ..statusCode = upstream.statusCode
        ..contentLength = upstream.contentLength
        ..headers.contentType = ContentType('audio', 'mp4');
      for (final String name in const <String>[
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
      ]) {
        final String? value = upstream.headers.value(name);
        if (value != null) response.headers.set(name, value);
      }
    }

    // ffmpeg 每次 seek 都会断开旧连接：断了就停掉上游。
    bool clientGone = false;
    unawaited(
      response.done.then<void>(
        (_) => clientGone = true,
        onError: (Object _) => clientGone = true,
      ),
    );
    final BytesBuilder head = BytesBuilder(copy: false);
    int unflushed = 0;
    await for (final List<int> chunk in upstream) {
      if (clientGone) return;
      List<int> out = chunk;
      if (!headSent) {
        if (fromStart) {
          head.add(chunk);
          if (head.length < 8) continue;
          out = head.takeBytes();
          if (!isIsoBmffStart(out)) {
            throw const HttpException('public media: not an ISO BMFF track');
          }
        }
        sendHead();
      }
      response.add(out);
      unflushed += out.length;
      if (unflushed >= _flushBytes) {
        unflushed = 0;
        await response.flush();
      }
    }
    if (!headSent) {
      throw const HttpException('public media: empty body');
    }
  }

  /// 头没发出给 502；头已发出时断连（Content-Length 已承诺，留着 ffmpeg 会一直等）。
  Future<void> _abort(HttpResponse response) async {
    try {
      response.statusCode = HttpStatus.badGateway;
      await response.close();
    } on Object {
      try {
        (await response.detachSocket(writeHeaders: false)).destroy();
      } on Object {
        // 连接已经不在了。
      }
    }
  }
}

/// [head] 是不是一段 ISO BMFF（fMP4 / DASH 分段）的开头：第一个 box 的类型在 4..8 字节。
/// 纯函数。
bool isIsoBmffStart(List<int> head) {
  if (head.length < 8) return false;
  final String type = String.fromCharCodes(head.sublist(4, 8));
  return type == 'ftyp' || type == 'styp';
}
