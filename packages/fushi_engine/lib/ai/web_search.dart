/// 通用联网搜索：给 AI 功能用的「搜关键词 → 取结果页正文」接口。
///
/// [WebKnowledgeClient]（`web_knowledge.dart`）只查固定的资料站（MediaWiki / ANN /
/// TVmaze）；歌词、主题曲名这类东西散在任意网站上，需要真正的搜索引擎。和资料站一样
/// **由 app 自己去搜、去抓**，AI 只读抓回来的文本——行为与 AI 提供商有没有联网工具无关。
///
/// 后端（[WebSearchKind]）：
/// * SearXNG（自建或公共实例）：`GET <endpoint>/search?q=&format=json`，实例需在
///   `settings.yml` 的 `search.formats` 里打开 `json`；
/// * Brave Search API：`GET https://api.search.brave.com/res/v1/web/search?q=`，
///   `X-Subscription-Token` 头带 API key。
///
/// 出站一律经 `createAppHttpClient()`（应用代理 + 连接超时）。
///
/// 抓结果页的 SSRF 防护（搜索结果是不可信输入，不能让它把请求引到本机 / 局域网）用
/// `utils/net/public_net_guard.dart` 那一套：只连公网地址、重定向在这里手动逐跳跟（最多
/// [kWebSearchMaxRedirects] 跳，每跳过 [isPublicNetTarget]）、按已校验 IP 建连
/// （[pinPublicNetConnections]，走代理时也钉死 IP）。
///
/// SearXNG 实例地址是用户自己配的（常是局域网自建），搜索请求不受这套限制。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/ai/web_knowledge.dart' show webKnowledgeHtmlToText;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/utils/net/app_user_agent.dart';
import 'package:fushi_engine/utils/net/public_net_guard.dart';
import 'package:http/http.dart' as http;

/// 单个响应体（搜索 JSON / 结果页 HTML）的字节上限。
const int kWebSearchMaxResponseBytes = 4 * 1024 * 1024;

/// 抓结果页时最多跟几跳重定向。
const int kWebSearchMaxRedirects = 5;

/// 搜索后端。
enum WebSearchKind {
  searxng,
  brave;

  static WebSearchKind? fromName(Object? name) {
    for (final WebSearchKind k in values) {
      if (k.name == name) return k;
    }
    return null;
  }
}

/// 用户配置的搜索后端。[isUsable] 为假时视为没配（调用方当作「不联网搜索」）。
class WebSearchConfig {
  const WebSearchConfig({required this.kind, this.endpoint, this.apiKey});

  /// 从散字段建（服务端 yaml 等手写配置）：去首尾空白，空串当没填；未知后端 → null。
  static WebSearchConfig? fromFields({
    required Object? kind,
    Object? endpoint,
    Object? apiKey,
  }) {
    final WebSearchKind? k = WebSearchKind.fromName(kind);
    if (k == null) return null;
    return WebSearchConfig(
      kind: k,
      endpoint: _nonBlank(endpoint),
      apiKey: _nonBlank(apiKey),
    );
  }

  /// 偏好里的 JSON（`{"kind":"brave","apiKeyB64":"…"}`）。坏 JSON / 未知后端 → null。
  static WebSearchConfig? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    return decoded is Map ? fromJson(decoded.cast<String, Object?>()) : null;
  }

  /// 读 [toJson] 的形状。API key 与 `ai_providers` 同一存法：`apiKeyB64`（base64）；
  /// 没有它时读旧版明文 `apiKey`（本功能最早一版这样写），下次写回即迁成 base64
  /// （[needsStorageMigration]）。
  static WebSearchConfig? fromJson(Map<String, Object?> json) {
    final String? encoded = _nonBlank(json['apiKeyB64']);
    return fromFields(
      kind: json['kind'],
      endpoint: json['endpoint'],
      apiKey: encoded != null ? _unb64(encoded) : json['apiKey'],
    );
  }

  /// 偏好原串还是旧版明文 key 的形状（有 `apiKey`）→ 该按 [encode] 重写一遍。
  static bool needsStorageMigration(String? raw) {
    if (raw == null || raw.trim().isEmpty) return false;
    try {
      final Object? decoded = jsonDecode(raw);
      return decoded is Map && decoded.containsKey('apiKey');
    } on FormatException {
      return false;
    }
  }

  final WebSearchKind kind;

  /// SearXNG 实例根地址（如 `https://searx.example.org`）。Brave 不用。
  final String? endpoint;

  /// Brave 的订阅 token；SearXNG 不用（实例自带鉴权的可放进 [endpoint] 的 query）。
  final String? apiKey;

  /// 配全了没有：SearXNG 要一个 http(s) 根地址，Brave 要 key。
  bool get isUsable => switch (kind) {
    WebSearchKind.searxng => searxngBase != null,
    WebSearchKind.brave => apiKey != null,
  };

  /// 规范化后的 SearXNG 根地址；不是合法的 http(s) 地址 → null。
  Uri? get searxngBase {
    final String? raw = endpoint;
    if (raw == null) return null;
    final Uri? uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasAuthority) return null;
    if (uri.scheme != 'https' && uri.scheme != 'http') return null;
    return uri;
  }

  /// API key 在 JSON 里 base64 存放，与 `AiProviderConfig.toJson` 的 `apiKeyB64` 同一
  /// 口径：**遮蔽不是加密**，真正的纪律是隔离——`ai_web_search` 登记在
  /// 偏好键登记表的凭据声明（`kFushiPrefRegistry`） 与设备本地清单。
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    if (endpoint != null) 'endpoint': endpoint,
    if (apiKey != null) 'apiKeyB64': base64Encode(utf8.encode(apiKey!)),
  };

  String encode() => jsonEncode(toJson());

  @override
  bool operator ==(Object other) =>
      other is WebSearchConfig &&
      other.kind == kind &&
      other.endpoint == endpoint &&
      other.apiKey == apiKey;

  @override
  int get hashCode => Object.hash(kind, endpoint, apiKey);
}

String? _nonBlank(Object? v) =>
    v is String && v.trim().isNotEmpty ? v.trim() : null;

/// base64 → 文本；坏值当没填（与 `ai_provider_config.dart` 的 `_unb64` 同口径）。
String? _unb64(String raw) {
  try {
    return utf8.decode(base64Decode(raw));
  } on FormatException {
    return null;
  }
}

/// 一条搜索结果。
class WebSearchHit {
  const WebSearchHit({
    required this.title,
    required this.url,
    this.snippet = '',
  });

  final String title;
  final Uri url;

  /// 搜索引擎给的摘要（纯文本）。
  final String snippet;

  @override
  String toString() => 'WebSearchHit($title, $url)';
}

/// 抓回来的一页正文。
class WebSearchPage {
  const WebSearchPage({
    required this.url,
    required this.title,
    required this.text,
  });

  final Uri url;
  final String title;

  /// 剥掉标签后的纯文本（已截断）。
  final String text;
}

/// 通用搜索客户端。所有失败只记诊断日志、返回空，不抛：联网搜索是锦上添花，
/// 不能让调用它的 AI 流程（字幕生成等）整体失败。
class WebSearchClient {
  /// [client] 发搜索请求；抓结果页用 [pageClient]，没给就用 [client]；两个都没给时
  /// 另建一个按已校验地址建连的客户端（[pinPublicNetConnections]，见库注释）。
  /// [resolveHost] 是抓页前校验主机名用的解析器，[proxyDirective] 是抓页出口
  /// （默认应用代理设置）。
  WebSearchClient({
    required this.config,
    http.Client? client,
    http.Client? pageClient,
    PublicNetHostResolver? resolveHost,
    PublicNetProxyDirective? proxyDirective,
    this.requestTimeout = const Duration(seconds: 20),
  }) : _client = client ?? createAppHttpIoClient(),
       _ownsClient = client == null,
       _resolveHost = resolveHost ?? systemPublicNetLookup,
       _pageClient =
           pageClient ??
           client ??
           createAppHttpIoClient(
             configure: (HttpClient c) => pinPublicNetConnections(
               c,
               resolveHost: resolveHost ?? systemPublicNetLookup,
               proxyDirective: proxyDirective ?? appPublicNetProxyDirective,
             ),
           ),
       _ownsPageClient = pageClient == null && client == null;

  final WebSearchConfig config;
  final http.Client _client;
  final bool _ownsClient;
  final http.Client _pageClient;
  final bool _ownsPageClient;
  final PublicNetHostResolver _resolveHost;
  final Duration requestTimeout;

  bool get isEnabled => config.isUsable;

  void close() {
    if (_ownsClient) _client.close();
    if (_ownsPageClient) _pageClient.close();
  }

  /// 搜 [query]，最多 [limit] 条。
  Future<List<WebSearchHit>> search(String query, {int limit = 8}) async {
    final String q = query.trim();
    if (q.isEmpty || limit <= 0 || !config.isUsable) {
      return const <WebSearchHit>[];
    }
    try {
      final List<WebSearchHit> hits = switch (config.kind) {
        WebSearchKind.searxng => parseSearxngResults(
          await _get(_searxngUri(q), accept: 'application/json'),
        ),
        WebSearchKind.brave => parseBraveResults(
          await _get(
            Uri.https('api.search.brave.com', '/res/v1/web/search', {
              'q': q,
              'count': '${limit.clamp(1, 20)}',
            }),
            accept: 'application/json',
            headers: <String, String>{
              'X-Subscription-Token': config.apiKey ?? '',
            },
          ),
        ),
      };
      return hits.take(limit).toList();
    } catch (e) {
      engineLog.logDiagnostic(
        'webSearch.search',
        '${config.kind.name} "$q" failed: $e',
      );
      return const <WebSearchHit>[];
    }
  }

  /// 取 [url] 的正文（HTML 剥成文本，截到 [maxChars]）。不安全的地址（含重定向途经的
  /// 任一跳）/ 失败 → null。
  Future<WebSearchPage?> fetchPage(
    Uri url, {
    String title = '',
    int maxChars = 20000,
  }) async {
    try {
      final String? body = await _fetchFollowingRedirects(
        url,
      ).timeout(requestTimeout);
      if (body == null) return null;
      final String text = webKnowledgeHtmlToText(body);
      return WebSearchPage(
        url: url,
        title: title,
        text: text.length > maxChars ? text.substring(0, maxChars) : text,
      );
    } catch (e) {
      engineLog.logDiagnostic('webSearch.fetch', '$url failed: $e');
      return null;
    }
  }

  /// 手动跟重定向：每一跳先过 [isPublicNetTarget] 再发请求。哪一跳不安全 /
  /// 跳数超限 → null（记诊断日志）。
  Future<String?> _fetchFollowingRedirects(Uri url) async {
    Uri current = url;
    for (int hop = 0; hop <= kWebSearchMaxRedirects; hop++) {
      if (!await isPublicNetTarget(current, resolve: _resolveHost)) {
        engineLog.logDiagnostic(
          'webSearch.fetch',
          'refused non-public target $current (from $url)',
        );
        return null;
      }
      final http.StreamedResponse response = await _send(
        _pageClient,
        current,
        accept: 'text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.5',
      );
      if (_isRedirectStatus(response.statusCode)) {
        final String? location = response.headers['location'];
        unawaited(response.stream.drain<void>().catchError((Object _) {}));
        if (location == null || location.trim().isEmpty) {
          throw StateError(
            'HTTP ${response.statusCode} without Location for ${current.host}',
          );
        }
        current = current.resolve(location.trim());
        continue;
      }
      return _readBody(response, current);
    }
    engineLog.logDiagnostic(
      'webSearch.fetch',
      'too many redirects from $url (> $kWebSearchMaxRedirects)',
    );
    return null;
  }

  Uri _searxngUri(String q) {
    final Uri base = config.searxngBase!;
    final String path = base.path.endsWith('/')
        ? '${base.path}search'
        : '${base.path}/search';
    return base.replace(
      path: path,
      queryParameters: <String, String>{
        ...base.queryParameters,
        'q': q,
        'format': 'json',
      },
    );
  }

  Future<String> _get(
    Uri uri, {
    required String accept,
    Map<String, String> headers = const <String, String>{},
  }) async {
    final http.StreamedResponse response = await _send(
      _client,
      uri,
      accept: accept,
      headers: headers,
    ).timeout(requestTimeout);
    return _readBody(response, uri).timeout(requestTimeout);
  }

  /// 发一个 GET，**不**自动跟重定向（抓页的重定向由 [_fetchFollowingRedirects] 逐跳校验）。
  Future<http.StreamedResponse> _send(
    http.Client client,
    Uri uri, {
    required String accept,
    Map<String, String> headers = const <String, String>{},
  }) {
    final http.Request request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers['User-Agent'] = fushiUserAgent('web-search')
      ..headers['Accept'] = accept
      ..headers.addAll(headers);
    return client.send(request);
  }

  static bool _isRedirectStatus(int status) =>
      status == 301 ||
      status == 302 ||
      status == 303 ||
      status == 307 ||
      status == 308;

  Future<String> _readBody(http.StreamedResponse response, Uri uri) async {
    if (response.statusCode != 200) {
      unawaited(response.stream.drain<void>().catchError((Object _) {}));
      throw StateError('HTTP ${response.statusCode} for ${uri.host}');
    }
    final List<int> bytes = <int>[];
    await for (final List<int> chunk in response.stream) {
      bytes.addAll(chunk);
      if (bytes.length > kWebSearchMaxResponseBytes) {
        throw StateError('response from ${uri.host} exceeds size cap');
      }
    }
    return utf8.decode(bytes, allowMalformed: true);
  }
}

/// SearXNG `format=json` → 结果。坏 JSON 抛 [FormatException]。
List<WebSearchHit> parseSearxngResults(String body) {
  final Object? decoded = jsonDecode(body);
  final Object? results = decoded is Map ? decoded['results'] : null;
  if (results is! List) return const <WebSearchHit>[];
  return <WebSearchHit>[
    for (final Object? r in results)
      if (r is Map) ?_hit(r['title'], r['url'], r['content']),
  ];
}

/// Brave `web/search` → 结果。坏 JSON 抛 [FormatException]。
List<WebSearchHit> parseBraveResults(String body) {
  final Object? decoded = jsonDecode(body);
  final Object? web = decoded is Map ? decoded['web'] : null;
  final Object? results = web is Map ? web['results'] : null;
  if (results is! List) return const <WebSearchHit>[];
  return <WebSearchHit>[
    for (final Object? r in results)
      if (r is Map) ?_hit(r['title'], r['url'], r['description']),
  ];
}

WebSearchHit? _hit(Object? title, Object? url, Object? snippet) {
  if (url is! String) return null;
  final Uri? uri = Uri.tryParse(url);
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
    return null;
  }
  return WebSearchHit(
    title: title is String ? webKnowledgeHtmlToText(title).trim() : '',
    url: uri,
    snippet: snippet is String ? webKnowledgeHtmlToText(snippet).trim() : '',
  );
}
