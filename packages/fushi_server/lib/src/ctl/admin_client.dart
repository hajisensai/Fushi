/// 运行中 `fushi_server serve` 的 admin API 客户端（`fushi_server ctl` 用）。
///
/// 只走 WebUI 已有的 `/api/admin/*` JSON 面与 `Authorization: Bearer <admin_token>`
/// 通道，不另开协议：CLI 能做的事与 WebUI 一一对应，鉴权、限流、错误码都复用
/// [AdminServer] 那一份。
///
/// `tls: true` 时服务端用的是自签证书，这里**按指纹钉扎**接受它（与互联 client
/// 同一判据 [createPinnedHttpClient]），绝不无条件放行证书错误。
///
/// 另一种模式 [AdminClient.forInterconnect]：不经 fushi_server 的 admin 面，直接连
/// 一台**互联 host**（正在运行的 Fushi app 或 fushi_server 的互联端口），用 Basic
/// 鉴权（密码 = host token），admin 路径按 [interconnectPathFor] 翻成互联路径。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart'
    show
        CtlException,
        CtlHttpTransport,
        kCtlErrorUnauthorized,
        kCtlErrorUnreachable;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart';
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart';
import 'package:fushi_net_trust/fushi_net_trust.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/credential_http_proxy.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;

/// admin / 互联的旧错误回包可能只有人读文本，甚至为空。只在 HTTP 边界把
/// 这些状态翻成共享短码，原始 JSON（含业务 reason 等）保留在 [body]。
class AdminApiException extends CtlException {
  const AdminApiException(
    int status,
    String message, {
    super.body,
    String? code,
  }) : super(
         status == kCtlUsageErrorStatus
             ? 'usage'
             : status == 0
             ? kCtlErrorUnreachable
             : status == HttpStatus.unauthorized
             ? kCtlErrorUnauthorized
             : status == HttpStatus.conflict
             ? 'conflict'
             : code ?? 'http_$status',
         statusCode: status,
         message: message,
       );

  int get status => statusCode!;

  @override
  String get message => super.message!;

  @override
  String toString() => status <= 0 ? message : 'HTTP $status: $message';
}

/// server ctl 连接的两种 HTTP 通道。认证和路由由具体类型决定，配置读取、
/// TLS 装配和流式请求由二者共用。
sealed class AdminClient extends CtlHttpTransport {
  factory AdminClient({
    required Uri baseUri,
    required String token,
    HttpClient? httpClient,
    Duration timeout,
  }) = ServerAdminTransport;

  factory AdminClient.interconnect({
    required Uri baseUri,
    required String password,
    HttpClient? httpClient,
    Duration timeout,
  }) = InterconnectTransport;

  AdminClient._({
    required super.baseUri,
    required this.token,
    required super.authorization,
    required this.timeout,
    required HttpClient? httpClient,
  }) : super(
         requestTimeout: timeout,
         // 每个请求都带凭据。回环 / 明文目标恒直连，绝不交给环境代理。
         httpClient: withCredentialProxyPolicy(
           httpClient ?? createTrustedHttpClient(),
         ),
       );

  /// 连 [url] 上的互联 host。
  ///
  /// https 时 host 用的是自签证书：给了 [fingerprint] 就按指纹钉扎；没给就**只对
  /// 这一个显式指定的 host:port** 放行证书校验失败（用户在命令行上点名了它，
  /// 等价于互联 client 首次连接时的 TOFU）。其它主机名 / 端口的坏证书照样拒绝。
  /// 走不可信网络时请用 `--fingerprint` 钉死（host 的「互联」设置页 / 配对时可见）。
  static AdminClient forInterconnect({
    required String url,
    required String password,
    String? fingerprint,
  }) {
    final Uri baseUri = Uri.parse(url.trim());
    if (!baseUri.hasScheme ||
        baseUri.host.isEmpty ||
        !<String>{'http', 'https'}.contains(baseUri.scheme)) {
      throw AdminApiException(
        0,
        tr(
          '无效的 --interconnect: $url（要写成 http(s)://host:port）',
          'Invalid --interconnect: $url (must look like http(s)://host:port)',
        ),
      );
    }
    if (password.isEmpty) {
      throw AdminApiException(
        0,
        tr(
          '缺 host 密码：用 --password 或环境变量 FUSHI_HOST_PASSWORD',
          'Missing host password: use --password or the FUSHI_HOST_PASSWORD environment variable',
        ),
      );
    }
    final String? pin = _nonEmpty(fingerprint);
    final HttpClient http = baseUri.scheme == 'https' && pin != null
        ? createPinnedHttpClient(expectedFingerprint: pin)
        : createTrustedHttpClient();
    if (baseUri.scheme == 'https' && pin == null) {
      http.badCertificateCallback =
          (X509Certificate cert, String host, int port) =>
              host == baseUri.host && port == baseUri.port;
    }
    return AdminClient.interconnect(
      baseUri: baseUri,
      password: password,
      httpClient: http,
    );
  }

  /// 由服务端配置推出地址与凭据。
  ///
  /// * [url] 覆盖地址（如 `https://nas.local:38780`）；缺省按配置的
  ///   `admin_bind` / `admin_port` / `tls` 推本机地址（通配 bind 换成回环）。
  /// * [token] 覆盖 `admin_token`。
  /// * [fingerprint] 覆盖 TLS 钉扎指纹；缺省读数据目录里服务端自己的证书。
  ///
  /// 配置缺凭据 / admin 端口被关 / TLS 证书读不到时抛 [AdminApiException]（status 0）。
  static Future<AdminClient> fromConfig(
    ServerConfig config, {
    String? url,
    String? token,
    String? fingerprint,
  }) async {
    final String? resolvedToken =
        _nonEmpty(token) ?? _nonEmpty(config.adminToken);
    if (resolvedToken == null) {
      throw AdminApiException(
        0,
        tr(
          '配置里没有 admin_token；先跑 fushi_server admin reset-token',
          'The config has no admin_token; run fushi_server admin reset-token first',
        ),
      );
    }
    final Uri baseUri;
    if (_nonEmpty(url) != null) {
      baseUri = Uri.parse(url!.trim());
      if (!baseUri.hasScheme || baseUri.host.isEmpty) {
        throw AdminApiException(
          0,
          tr(
            '无效的 --url: $url（要写成 http(s)://host:port）',
            'Invalid --url: $url (must look like http(s)://host:port)',
          ),
        );
      }
    } else {
      if (config.adminPort <= 0) {
        throw AdminApiException(
          0,
          tr(
            '配置里 admin_port 为 0（WebUI / admin API 已关闭），ctl 无处可连',
            'admin_port is 0 in the config (WebUI / admin API disabled); ctl has nowhere to connect',
          ),
        );
      }
      baseUri = Uri(
        scheme: config.tls ? 'https' : 'http',
        host: adminLoopbackHost(config.adminBind),
        port: config.adminPort,
      );
    }
    final HttpClient? http = baseUri.scheme == 'https'
        ? createPinnedHttpClient(
            expectedFingerprint:
                _nonEmpty(fingerprint) ?? await _localFingerprint(config),
          )
        : null;
    return AdminClient(
      baseUri: baseUri,
      token: resolvedToken,
      httpClient: http,
    );
  }

  /// admin 模式是 admin_token；互联模式是 host 密码。
  final String token;
  final Duration timeout;

  /// true = 直连互联 host（[AdminClient.forInterconnect]）。
  bool get interconnect;

  Future<Object?> get(String path, {Map<String, String>? query}) =>
      send('GET', path, query: query);

  Future<Object?> post(
    String path, {
    Object? body,
    Map<String, String>? query,
  }) => send('POST', path, body: body, query: query);

  Future<Object?> put(String path, {Object? body}) =>
      send('PUT', path, body: body);

  Future<Object?> delete(String path, {Map<String, String>? query}) =>
      send('DELETE', path, query: query);

  /// 发一个请求，返回解析后的 JSON（空响应体返回 null）。
  ///
  /// [path] 是 `/api/admin/...` 形式的绝对路径；路径里的 id 由调用方用
  /// [adminPathSegment] 编码。非 2xx 抛 [AdminApiException]。
  Future<Object?> send(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
  }) => call(method, path, query: query, body: body);

  /// 发一段原始字节（分块上传用）：[headers] 原样带上，[bytes] 作请求体。
  Future<Object?> sendBytes(
    String method,
    String path, {
    required List<int> bytes,
    Map<String, String>? query,
    Map<String, String> headers = const <String, String>{},
  }) => sendRequest(
    method,
    path,
    query: query,
    write: (HttpClientRequest request) async {
      headers.forEach(request.headers.set);
      request.headers.contentType = ContentType.binary;
      request.contentLength = bytes.length;
      request.add(bytes);
    },
  );

  /// 把 [file] 作请求体流式发出（不整读进内存）：host 任务输入动辄几百 MB 到 GB。
  /// 请求体写出阶段不受 [timeout] 约束（[sendRequest] 只对建连与等响应计时），所以大文件
  /// 跨网上传不会被 30/60 s 超时切断。
  Future<Object?> sendFile(
    String method,
    String path, {
    required File file,
    Map<String, String>? query,
  }) => sendRequest(
    method,
    path,
    query: query,
    write: (HttpClientRequest request) async {
      request.headers.contentType = ContentType.binary;
      request.contentLength = await file.length();
      await request.addStream(file.openRead());
    },
  );

  // 互联面的 400 和部分 host 响应是纯文本。
  @override
  String nonJsonResponse(int status, String text) => text;

  @override
  AdminApiException httpFailure(
    int status,
    String reason,
    String text,
    Object? body,
  ) {
    final Map<String, Object?> fields = body is Map<String, Object?>
        ? body
        : const <String, Object?>{};
    final Object? code = fields['code'] ?? fields['reason'];
    final String message =
        (fields['error'] ?? fields['message'])?.toString() ??
        (text.isEmpty ? reason : text);
    return AdminApiException(
      status,
      message,
      body: body,
      code: code is String ? code : null,
    );
  }

  @override
  AdminApiException connectionFailure(String method, Uri uri, Exception error) {
    if (error is TimeoutException) {
      return AdminApiException(
        0,
        tr('请求超时: $method $uri', 'Request timed out: $method $uri'),
      );
    }
    if (error is HandshakeException) {
      return AdminApiException(
        0,
        tr(
          'TLS 握手失败（证书指纹不符？）: $uri ${error.message}',
          'TLS handshake failed (certificate fingerprint mismatch?): $uri ${error.message}',
        ),
      );
    }
    final String detail = switch (error) {
      SocketException() => error.message,
      HttpException() => error.message,
      _ => error.toString(),
    };
    return AdminApiException(
      0,
      tr(
        '连不上 $uri（${interconnect ? 'Fushi 的互联服务开着吗？' : 'fushi_server serve 在跑吗？'}）: $detail',
        'Cannot connect to $uri (${interconnect ? 'is the Fushi interconnect service running?' : 'is fushi_server serve running?'}): $detail',
      ),
    );
  }
}

final class ServerAdminTransport extends AdminClient {
  ServerAdminTransport({
    required super.baseUri,
    required String token,
    super.httpClient,
    super.timeout = const Duration(seconds: 30),
  }) : super._(token: token, authorization: 'Bearer $token');

  @override
  bool get interconnect => false;
}

final class InterconnectTransport extends AdminClient {
  InterconnectTransport({
    required super.baseUri,
    required String password,
    super.httpClient,
    super.timeout = const Duration(seconds: 60),
  }) : super._(
         token: password,
         authorization: 'Basic ${base64Encode(utf8.encode('fushi:$password'))}',
       );

  @override
  bool get interconnect => true;

  @override
  String routePath(String path) => interconnectPathFor(path);
}

/// 通配 bind（`0.0.0.0` / `::` / 空）换成对应的回环地址；具体地址原样用。
String adminLoopbackHost(String bind) {
  final String b = bind.trim();
  if (b.isEmpty || b == '0.0.0.0') return '127.0.0.1';
  if (b == '::' || b == '[::]') return '::1';
  return b;
}

/// [AdminApiException.status] 取这个值 = 本地判定的用法错误（没发请求），ctl 退出码 64。
const int kCtlUsageErrorStatus = -64;

/// 互联模式下 admin 路径 → 互联路径：`/api/admin/host/<x>` → `/api/<x>`（admin 代理
/// 本来就是这么转的），`/api/admin/downloads…` → `/api/downloads…`（同一份
/// `HostDownloadHost`）。其余 admin 接口（状态、库根、模型、Anki…）只有 fushi_server
/// 有，互联 host 上不存在，直接报用法错误而不是发一个注定 404 的请求。
String interconnectPathFor(String adminPath) {
  const String host = '/api/admin/host/';
  const String downloads = '/api/admin/downloads';
  if (adminPath.startsWith(host)) {
    return '/api/${adminPath.substring(host.length)}';
  }
  if (adminPath == downloads || adminPath.startsWith('$downloads/')) {
    return '/api/downloads${adminPath.substring(downloads.length)}';
  }
  throw AdminApiException(
    kCtlUsageErrorStatus,
    tr(
      '$adminPath 只有 fushi_server 的 admin 面有；--interconnect 模式支持 downloads / videos / books / '
          'audiobooks / manga / dict / metadata / scrape search|identify / collections / tags / host <METHOD> <path>',
      '$adminPath exists only on the fushi_server admin surface; --interconnect mode supports downloads / videos / books / '
          'audiobooks / manga / dict / metadata / scrape search|identify / collections / tags / host <METHOD> <path>',
    ),
  );
}

/// 编码一个路径段（id 里可能有 `/`、空格等）。
String adminPathSegment(String value) => Uri.encodeComponent(value);

Future<String> _localFingerprint(ServerConfig config) async {
  // 只读、不生成：证书不存在说明服务端从没以 tls 起过，生成一张新的只会钉错。
  final File cert = File(
    p.join(
      ServerPaths(
        config.dataDir,
      ).area(EngineStorageArea.interconnectTlsIdentity).path,
      'identity-cert.pem',
    ),
  );
  if (!await cert.exists()) {
    throw AdminApiException(
      0,
      tr(
        '找不到服务端 TLS 证书 ${cert.path}；先启动一次 serve，或用 --fingerprint 指定',
        'Server TLS certificate not found: ${cert.path}; start serve once, or specify --fingerprint',
      ),
    );
  }
  return FushiTlsIdentityStore.fingerprintOf(await cert.readAsString());
}

String? _nonEmpty(String? value) {
  final String? v = value?.trim();
  return v == null || v.isEmpty ? null : v;
}
