import 'dart:convert';
import 'dart:io';

/// 假服务器学哪一家（差异见 `greader_api.dart` 文件头）。
enum FakeGReaderKind { freshRss, miniflux }

class FakeArticle {
  FakeArticle(this.id, this.feed, {this.read = false, this.starred = false});

  final int id;
  final int feed;
  bool read;
  bool starred;
}

/// 本机上的一台 Google Reader 兼容服务器：真的走 HTTP，行为照 FreshRSS / Miniflux 源码。
class FakeGReaderServer {
  FakeGReaderServer._(this._server, this.kind);

  static Future<FakeGReaderServer> start(FakeGReaderKind kind) async {
    final FakeGReaderServer fake = FakeGReaderServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      kind,
    );
    fake._server.listen(fake._handle);
    return fake;
  }

  final HttpServer _server;
  late final int _port = _server.port;
  final FakeGReaderKind kind;
  final List<FakeArticle> articles = <FakeArticle>[];

  String password = 'pa ss&=';
  String session = 'alice/1';

  /// 一页最多给几个 id（盖过请求里的 `n`）。
  int idsPage = 1000;

  /// 非 null：除登录外的请求都回这个状态码。
  int? failWith;

  /// 非 null：`edit-tag` 收到就回这个状态码，不生效。
  int? failEditWith;

  /// 真的改了状态，但把连接掐断：客户端以为没送到。
  bool dropEditReply = false;

  /// 收到 `edit-tag` 后、应答之前调一次。
  Future<void> Function()? duringEdit;

  /// 条目正文多大。
  int contentBytes = 10;

  /// `方法 路径` 逐条记录。
  final List<String> log = <String>[];

  /// 收到的 `edit-tag`：`+read:<十进制 id,…>`。
  final List<String> edits = <String>[];

  int get logins => log
      .where((String l) => l.endsWith('ClientLogin') && !l.contains('404'))
      .length;

  Uri get site => Uri.parse('http://127.0.0.1:$_port');

  String get _root =>
      kind == FakeGReaderKind.freshRss ? '/api/greader.php' : '';

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final Map<String, List<String>> form = request.method == 'POST'
        ? Uri(query: await utf8.decodeStream(request)).queryParametersAll
        : const <String, List<String>>{};
    if (!request.uri.path.startsWith('$_root/')) {
      log.add('${request.method} ${request.uri.path} 404');
      return _reply(request, 404, 'Not Found');
    }
    final String path = request.uri.path.substring(_root.length + 1);
    log.add('${request.method} $path');
    if (path == 'accounts/ClientLogin') {
      if (form['Email']?.single != 'alice' ||
          form['Passwd']?.single != password) {
        return _reply(request, 401, 'Unauthorized!');
      }
      return _reply(request, 200, 'SID=$session\nLSID=null\nAuth=$session\n');
    }
    if (failWith case final int status) {
      return _reply(request, status, 'Service Unavailable!');
    }
    final bool byForm =
        kind == FakeGReaderKind.miniflux && request.method == 'POST';
    final bool allowed = byForm
        ? form['T']?.single == session
        : request.headers.value('authorization') == 'GoogleLogin auth=$session';
    if (!allowed) return _reply(request, 401, 'Unauthorized');
    final Map<String, String> query = request.uri.queryParameters;
    switch (path) {
      case 'reader/api/0/token':
        return _reply(request, 200, '$session\n');
      case 'reader/api/0/subscription/list':
        return _json(request, <String, Object?>{
          'subscriptions': <Object?>[
            for (final int feed in <int>[1, 2])
              <String, Object?>{
                'id': 'feed/$feed',
                'title': 'Feed $feed',
                'categories': <Object?>[
                  <String, String>{'id': 'user/-/label/News', 'label': 'News'},
                ],
              },
          ],
        });
      case 'reader/api/0/unread-count' when kind == FakeGReaderKind.freshRss:
        int unread(int? feed) => articles
            .where(
              (FakeArticle a) => !a.read && (feed == null || a.feed == feed),
            )
            .length;
        return _json(request, <String, Object?>{
          'max': unread(null),
          'unreadcounts': <Object?>[
            for (final int feed in <int>[1, 2])
              <String, Object?>{'id': 'feed/$feed', 'count': unread(feed)},
            <String, Object?>{
              'id': 'user/-/state/com.google/reading-list',
              'count': unread(null),
            },
          ],
        });
      case 'reader/api/0/stream/items/ids':
        return _ids(request, query);
      case 'reader/api/0/stream/items/contents':
        return _contents(request, form['i'] ?? const <String>[]);
      case 'reader/api/0/edit-tag':
        return _editTag(request, form);
      default:
        // Miniflux 对没实现的端点回 200 + `[]`。
        return kind == FakeGReaderKind.miniflux
            ? _json(request, const <Object?>[])
            : _reply(request, 400, 'Bad Request!');
    }
  }

  Future<void> _ids(HttpRequest request, Map<String, String> query) {
    final String stream = query['s']!;
    final bool unread = query['xt'] == 'user/-/state/com.google/read';
    final List<int> all = <int>[
      for (final FakeArticle a in articles)
        if ((!unread || !a.read) &&
            (stream.endsWith('/reading-list') ||
                (stream.endsWith('/starred') && a.starred) ||
                stream == 'feed/${a.feed}'))
          a.id,
    ]..sort((int a, int b) => b.compareTo(a));
    final String? c = query['c'];
    final List<int> rest = switch (c) {
      null => all,
      _ when kind == FakeGReaderKind.miniflux =>
        all.skip(int.parse(c)).toList(),
      _ => all.where((int id) => id < int.parse(c)).toList(),
    };
    final List<int> page = rest.take(idsPage).toList();
    return _json(request, <String, Object?>{
      'itemRefs': <Object?>[
        for (final int id in page) <String, String>{'id': '$id'},
      ],
      // FreshRSS 满页就给，哪怕后面已经没有了；Miniflux 按总数算。
      if (kind == FakeGReaderKind.freshRss
          ? page.length >= idsPage
          : page.length < rest.length)
        'continuation': kind == FakeGReaderKind.freshRss
            ? '${page.last}'
            : '${all.length - rest.length + page.length}',
    });
  }

  static int _parseId(String raw) =>
      int.parse(raw.substring(raw.lastIndexOf('/') + 1), radix: 16);

  Future<void> _contents(HttpRequest request, List<String> raw) {
    final Set<int> ids = raw.map(_parseId).toSet();
    final String user = kind == FakeGReaderKind.miniflux ? '7' : '-';
    return _json(request, <String, Object?>{
      'items': <Object?>[
        for (final FakeArticle a in articles)
          if (ids.contains(a.id))
            <String, Object?>{
              'id':
                  'tag:google.com,2005:reader/item/'
                  '${a.id.toRadixString(16).padLeft(16, '0')}',
              'title': ' Article ${a.id} ',
              'published': 1700000000 + a.id % 1000,
              'canonical': <Object?>[
                <String, String>{'href': 'https://news.test/${a.id}'},
              ],
              'categories': <String>[
                'user/$user/state/com.google/reading-list',
                if (a.read) 'user/$user/state/com.google/read',
                if (a.starred) 'user/$user/state/com.google/starred',
              ],
              'origin': <String, String>{'streamId': 'feed/${a.feed}'},
              'summary': <String, String>{'content': 'x' * contentBytes},
            },
      ],
    });
  }

  Future<void> _editTag(
    HttpRequest request,
    Map<String, List<String>> form,
  ) async {
    if (failEditWith case final int status) {
      return _reply(request, status, 'no');
    }
    final List<int> ids = form['i']!.map(_parseId).toList();
    for (final (String field, bool value) in <(String, bool)>[
      ('a', true),
      ('r', false),
    ]) {
      for (final String tag in form[field] ?? const <String>[]) {
        final String name = tag.split('/').last;
        edits.add('${value ? '+' : '-'}$name:${ids.join(',')}');
        for (final FakeArticle a in articles) {
          if (!ids.contains(a.id)) continue;
          if (name == 'read') a.read = value;
          if (name == 'starred') a.starred = value;
        }
      }
    }
    await duringEdit?.call();
    if (dropEditReply) {
      (await request.response.detachSocket(writeHeaders: false)).destroy();
      return;
    }
    return _reply(request, 200, 'OK');
  }

  Future<void> _json(HttpRequest request, Object? body) =>
      _reply(request, 200, jsonEncode(body));

  Future<void> _reply(HttpRequest request, int status, String body) {
    request.response
      ..statusCode = status
      ..write(body);
    return request.response.close();
  }
}
