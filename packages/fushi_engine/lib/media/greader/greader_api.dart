/// Google Reader 兼容接口（FreshRSS、Miniflux 等自建 RSS 聚合服务）的协议层。
///
/// 协议事实以两家服务端源码为准（FreshRSS `p/api/greader.php`、Miniflux
/// `internal/googlereader/`）：
/// - 登录：`POST accounts/ClientLogin`（`Email` / `Passwd`），纯文本应答里的 `Auth=` 行是
///   会话令牌，之后带 `Authorization: GoogleLogin auth=…`。FreshRSS 用户名不合规回 400、
///   密码不对回 401；Miniflux 都回 401。
/// - 写操作另要 `T`（`GET reader/api/0/token`）。Miniflux 的**每个** POST（含读正文的
///   `stream/items/contents`）只认表单里的 `T`、不看请求头，所以两样一律都带。
/// - 列文章只用 `stream/items/ids` + `stream/items/contents`：Miniflux 没有
///   `stream/contents/*`，也没有 `unread-count`，没有的端点回 200 与空数组 `[]`。
/// - 条目 id 有十进制与 `tag:google.com,2005:reader/item/<16 位十六进制>` 两种写法。裸写时
///   16 位数字有歧义（FreshRSS 当十进制、Miniflux 当十六进制，而 FreshRSS 的 id 恰好是
///   16 位微秒时间戳），所以发出去的一律是带前缀的长写法。
/// - `continuation` 对调用方不透明：FreshRSS 给上一页最后一条的 id，Miniflux 给偏移量。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show computeWithRoots;
import 'package:http/http.dart' as http;

import 'package:fushi_engine/media/browser_feed.dart'
    show browserHeadlineTitle, isBrowserHeadlineLink;
import 'package:fushi_engine/media/greader/greader_models.dart';
import 'package:fushi_engine/utils/net/bounded_read.dart';
import 'package:fushi_engine/utils/net/url_input_normalizer.dart';

/// 失败的种类。界面、控制通道与离线队列只按它分支，不看状态码。
enum GReaderFailure {
  /// 用户名或密码不对，或保存的登录已被服务器拒绝。要用户重新登录。
  signInRejected,

  /// 这个地址上没有 Google Reader 兼容接口。
  notAService,

  /// 连不上、超时、限流或服务器自己出错（408 / 429 / 5xx）。过一阵可以再试。
  unavailable,

  /// 服务器在，但不收这个请求（其余 3xx / 4xx）。
  refused,

  /// 应答不是协议规定的样子。
  badResponse,

  /// 已经登录着另一个账号：要先退出（待发送的改动属于那个账号）。
  otherAccount,
}

/// [toString] 只含种类与状态码：不带地址、用户名、令牌，可以直接进日志。
class GReaderException implements Exception {
  const GReaderException(this.failure, [this.status]);

  final GReaderFailure failure;
  final int? status;

  @override
  String toString() =>
      'GReaderException(${failure.name}${status == null ? '' : ', $status'})';
}

/// 会话令牌失效（401）。只在 [GReaderApi] 与账号服务之间用：服务拿它换新令牌重放一次。
class GReaderUnauthorized implements Exception {
  const GReaderUnauthorized();

  @override
  String toString() => 'GReaderUnauthorized';
}

/// 用户填的服务器地址 → 依次试登录的接口根。
///
/// 没写协议按 `https`：这里紧接着就要发密码，不替用户选明文；局域网里只有 http 的
/// 服务要自己写 `http://`。FreshRSS 的接口在站点下的 `api/greader.php`，用户多半只填
/// 站点地址，所以两处都试；Miniflux 就在根上。
List<Uri> greaderBaseCandidates(String input) {
  String text = normalizeUrlInput(input);
  if (!text.contains('://')) text = 'https://$text';
  // 先看用户写的协议：[normalizeServerUrl] 会给不认识的协议再套一层 `http://`。
  final Uri? uri = RegExp(r'^https?://', caseSensitive: false).hasMatch(text)
      ? Uri.tryParse(normalizeServerUrl(text))
      : null;
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      text.length > 2048) {
    throw const FormatException('Expected an http(s) server address');
  }
  return <Uri>[
    uri,
    if (!uri.path.endsWith('greader.php'))
      uri.replace(path: '${uri.path}/api/greader.php'),
  ];
}

/// 登录并确定接口根。逐个候选地址试，第一个给出 `Auth=` 的就是。
Future<({Uri base, String auth})> greaderSignIn({
  required http.Client client,
  required List<Uri> bases,
  required String username,
  required String password,
  Duration timeout = GReaderApi.defaultTimeout,
}) async {
  GReaderException failure = const GReaderException(GReaderFailure.notAService);
  for (final Uri base in bases) {
    final ({int status, Uint8List? body}) response = await _send(
      client,
      'POST',
      base.replace(path: '${base.path}/accounts/ClientLogin'),
      form: <String, Object>{'Email': username, 'Passwd': password},
      timeout: timeout,
    );
    switch (response.status) {
      case 200:
        final String? auth = RegExp(
          r'^Auth=(\S+)\s*$',
          multiLine: true,
        ).firstMatch(_text(response.body ?? Uint8List(0)))?.group(1);
        if (auth != null) return (base: base, auth: auth);
      case 400 || 401 || 403:
        failure = GReaderException(
          GReaderFailure.signInRejected,
          response.status,
        );
      case final int status when _temporary(status):
        // 拒绝比「暂时不行」说明得更多，已经有了就不盖掉。
        if (failure.failure == GReaderFailure.notAService) {
          failure = GReaderException(GReaderFailure.unavailable, status);
        }
    }
  }
  throw failure;
}

/// 一次登录会话上的请求。令牌失效抛 [GReaderUnauthorized]，其余失败抛
/// [GReaderException]。不跟随重定向：令牌只发给用户填的那台服务器。
class GReaderApi {
  GReaderApi({
    required this.client,
    required this.base,
    required this.auth,
    this.timeout = defaultTimeout,
  });

  static const Duration defaultTimeout = Duration(seconds: 25);

  /// 一页最多要多少个 id（只有 id，1000 条约 40 KB）。
  static const int idsPageSize = 1000;

  static const int _maxBytes = 8 * 1024 * 1024;

  final http.Client client;
  final Uri base;
  final String auth;
  final Duration timeout;
  String? _token;

  Future<List<GReaderSubscription>> subscriptions() async {
    final Map<String, Object?> json = await _getMap('subscription/list');
    return <GReaderSubscription>[
      for (final Object? row in _list(json['subscriptions']))
        if (row case {'id': final String id} when id.isNotEmpty)
          GReaderSubscription(
            id: id,
            title: browserHeadlineTitle(row['title']) ?? id,
            folder: _list(row['categories'])
                .map((Object? c) => c is Map ? c['label'] : null)
                .whereType<String>()
                .where((String label) => label.isNotEmpty)
                .firstOrNull,
          ),
    ];
  }

  /// 各订阅的未读数。服务器没有这个端点（Miniflux）时是 null。
  Future<Map<String, int>?> unreadCounts() async {
    final Object? json = await _getJson('unread-count');
    if (json is! Map<String, Object?>) return null;
    return <String, int>{
      for (final Object? row in _list(json['unreadcounts']))
        if (row case {'id': final String id, 'count': final Object count})
          if (int.tryParse('$count') case final int value when value >= 0)
            GReaderStream.isAll(id) ? GReaderStream.all : id: value,
    };
  }

  /// [stream] 的一页条目 id，新的在前。[continuation] 是上一页给的。
  Future<({List<String> ids, String? continuation})> itemIds(
    String stream, {
    String? continuation,
  }) async {
    final Map<String, Object?> json =
        await _getMap('stream/items/ids', <String, Object>{
          's': stream == GReaderStream.unread ? GReaderStream.all : stream,
          if (stream == GReaderStream.unread) 'xt': GReaderStream.read,
          'n': '$idsPageSize',
          'c': ?continuation,
        });
    final Object? next = json['continuation'];
    return (
      ids: <String>[
        for (final Object? row in _list(json['itemRefs']))
          if (row is Map)
            if (greaderItemId('${row['id']}') case final String id) id,
      ],
      continuation: next == null || '$next'.isEmpty || '$next' == '0'
          ? null
          : '$next',
    );
  }

  /// [ids] 的标题、链接与状态，按 [ids] 的顺序；服务器已经没有的不在结果里。
  ///
  /// 应答里带全文（不取用）。一批的全文超过上限就对半拆开再要，单条自己就超限的略过。
  Future<List<GReaderEntry>> entries(List<String> ids) async {
    if (ids.isEmpty) return const <GReaderEntry>[];
    final Uint8List? body = await _post(
      'stream/items/contents',
      <String, Object>{
        'output': 'json',
        'i': ids.map(greaderLongItemId).toList(),
      },
    );
    if (body == null) {
      if (ids.length == 1) return const <GReaderEntry>[];
      final int half = ids.length ~/ 2;
      return <GReaderEntry>[
        ...await entries(ids.sublist(0, half)),
        ...await entries(ids.sublist(half)),
      ];
    }
    final List<GReaderEntry>? parsed = await computeWithRoots(
      parseGReaderEntries,
      body,
    );
    if (parsed == null) {
      throw const GReaderException(GReaderFailure.badResponse);
    }
    final Map<String, GReaderEntry> byId = <String, GReaderEntry>{
      for (final GReaderEntry e in parsed) e.id: e,
    };
    return ids.map((String id) => byId[id]).nonNulls.toList();
  }

  /// 把 [ids] 的一个状态设成 [value]。重复提交同一个值没有副作用。
  Future<void> setFlag(
    List<String> ids,
    GReaderFlag flag, {
    required bool value,
  }) => _post('edit-tag', <String, Object>{
    value ? 'a' : 'r': flag.tag,
    'i': ids.map(greaderLongItemId).toList(),
  });

  Future<Object?> _getJson(
    String path, [
    Map<String, Object> query = const <String, Object>{},
  ]) async {
    final Uint8List? body = await _request(
      'GET',
      path,
      query: <String, Object>{...query, 'output': 'json'},
    );
    try {
      if (body != null) return jsonDecode(_text(body));
    } on FormatException {
      // 同下：不是 JSON。
    }
    throw const GReaderException(GReaderFailure.badResponse);
  }

  Future<Map<String, Object?>> _getMap(
    String path, [
    Map<String, Object> query = const <String, Object>{},
  ]) async {
    final Object? json = await _getJson(path, query);
    if (json is Map<String, Object?>) return json;
    throw const GReaderException(GReaderFailure.badResponse);
  }

  Future<Uint8List?> _post(String path, Map<String, Object> form) async {
    final String token = _token ??= _text(
      await _request('GET', 'token') ?? Uint8List(0),
    ).trim();
    return _request('POST', path, form: <String, Object>{...form, 'T': token});
  }

  /// 200 的正文；超过 [_maxBytes] 是 null。
  Future<Uint8List?> _request(
    String method,
    String path, {
    Map<String, Object>? query,
    Map<String, Object>? form,
  }) async {
    final ({int status, Uint8List? body}) response = await _send(
      client,
      method,
      base.replace(
        path: '${base.path}/reader/api/0/$path',
        queryParameters: query,
      ),
      headers: <String, String>{'Authorization': 'GoogleLogin auth=$auth'},
      form: form,
      timeout: timeout,
      maxBytes: _maxBytes,
    );
    final int status = response.status;
    if (status == 200) return response.body;
    if (status == 401) throw const GReaderUnauthorized();
    throw GReaderException(
      _temporary(status) ? GReaderFailure.unavailable : GReaderFailure.refused,
      status,
    );
  }
}

bool _temporary(int status) => status == 408 || status == 429 || status >= 500;

String _text(Uint8List body) => utf8.decode(body, allowMalformed: true);

List<Object?> _list(Object? value) => value is List ? value : const <Object?>[];

/// 发一个请求并读完应答；正文超过 [maxBytes] 时 `body` 是 null。超时会真正中止请求；
/// 传输层失败统一成 [GReaderFailure.unavailable]（原异常里可能带地址，不往外带）。
Future<({int status, Uint8List? body})> _send(
  http.Client client,
  String method,
  Uri url, {
  required Duration timeout,
  Map<String, String> headers = const <String, String>{},
  Map<String, Object>? form,
  int maxBytes = 64 * 1024,
}) async {
  final Completer<void> abort = Completer<void>();
  final http.AbortableRequest request =
      http.AbortableRequest(method, url, abortTrigger: abort.future)
        ..followRedirects = false
        ..headers.addAll(headers);
  if (form != null) {
    request
      ..headers['Content-Type'] = 'application/x-www-form-urlencoded'
      ..body = Uri(queryParameters: form).query;
  }
  Future<({int status, Uint8List? body})> exchange() async {
    final http.StreamedResponse response = await client.send(request);
    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      return (status: response.statusCode, body: null);
    }
    try {
      return (
        status: 200,
        body: await readBoundedBytes(response.stream, maxBytes),
      );
    } on BodyTooLargeException {
      return (status: 200, body: null);
    }
  }

  try {
    return await exchange().timeout(timeout);
  } on TimeoutException {
    throw const GReaderException(GReaderFailure.unavailable);
  } on http.ClientException {
    throw const GReaderException(GReaderFailure.unavailable);
  } on IOException {
    throw const GReaderException(GReaderFailure.unavailable);
  } finally {
    abort.complete();
  }
}

/// `stream/items/contents` 的应答 → 条目；形状不对回 null。只留标题、链接、来源、时间与
/// 两个状态，正文、附件一概不取。在后台 isolate 里跑（应答带全文，可达数 MB）。
List<GReaderEntry>? parseGReaderEntries(Uint8List body) {
  final Object? json;
  try {
    json = jsonDecode(_text(body));
  } on FormatException {
    return null;
  }
  if (json is! Map || json['items'] is! List) return null;
  return <GReaderEntry>[
    for (final Object? item in _list(json['items']))
      if (item is Map)
        if (greaderItemId('${item['id']}') case final String id)
          _entry(id, item),
  ];
}

GReaderEntry _entry(String id, Map<Object?, Object?> item) {
  final Set<GReaderFlag> flags = <GReaderFlag>{
    for (final Object? category in _list(item['categories']))
      for (final GReaderFlag flag in GReaderFlag.values)
        if (flag.matches('$category')) flag,
  };
  final Uri? link =
      <Object?>[..._list(item['canonical']), ..._list(item['alternate'])]
          .map((Object? l) => l is Map ? l['href'] : null)
          .whereType<String>()
          .where((String href) => href.length <= 4096)
          .map((String href) => Uri.tryParse(href.trim()))
          .nonNulls
          .where(isBrowserHeadlineLink)
          .firstOrNull;
  final Object? origin = item['origin'];
  return GReaderEntry(
    id: id,
    streamId: origin is Map ? '${origin['streamId'] ?? ''}' : '',
    title: browserHeadlineTitle(item['title']) ?? link?.host ?? '—',
    link: link,
    published: int.tryParse('${item['published']}') ?? 0,
    read: flags.contains(GReaderFlag.read),
    starred: flags.contains(GReaderFlag.starred),
  );
}
