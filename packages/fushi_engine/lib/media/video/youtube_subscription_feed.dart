import 'dart:async';
import 'dart:convert';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show kYoutubeConnectTimeout, kYoutubeStreamReplayUserAgent;
import 'package:fushi_engine/utils/net/app_http.dart'
    show createAppHttpIoClient;
import 'package:fushi_engine/utils/net/bounded_read.dart' show readBoundedBytes;
import 'package:html/dom.dart' show Document;
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:xml/xml.dart';

final RegExp _channel = RegExp(r'^UC[A-Za-z0-9_-]{22}$');
final RegExp _playlist = RegExp(r'^[A-Za-z0-9_-]{2,128}$');
final RegExp _video = RegExp(r'^[A-Za-z0-9_-]{11}$');
const String _host = 'www.youtube.com';
const String _path = '/feeds/videos.xml';
const String _atom = 'http://www.w3.org/2005/Atom';
const String _yt = 'http://www.youtube.com/xml/schemas/2015';
const int _limit = 15;

/// YouTube 订阅拉取或解析失败的分类。
enum YoutubeSubscriptionFeedErrorKind {
  /// 服务端暂不可用（HTTP 5xx 或 429），附带 [YoutubeSubscriptionFeedException.statusCode]。
  serviceUnavailable,

  /// 链接指向的频道或播放列表不存在或无法解析（HTTP 400 / 404 / 410 或频道页缺少频道元数据）。
  invalidLink,

  /// 请求超时（HTTP 408 或底层超时）。
  timeout,

  /// 非预期响应（重定向、其他非 200 状态码、畸形 XML 或无效的订阅源内容）。
  invalidResponse,
}

/// YouTube 订阅拉取或解析失败的结构化异常。
///
/// 继承自 [http.ClientException]，与既有按 [http.ClientException] / [Exception]
/// 捕获网络或响应错误的调用点兼容，同时提供故障分类与 HTTP 状态码。
class YoutubeSubscriptionFeedException extends http.ClientException {
  YoutubeSubscriptionFeedException(
    this.kind,
    String message, {
    Uri? uri,
    this.statusCode,
  }) : super(message, uri);

  final YoutubeSubscriptionFeedErrorKind kind;
  final int? statusCode;

  @override
  String toString() {
    final String status = statusCode == null ? '' : ' ($statusCode)';
    return 'YoutubeSubscriptionFeedException(${kind.name}$status): $message';
  }
}

@immutable
class YoutubeSubscriptionVideo {
  const YoutubeSubscriptionVideo({
    required this.id,
    required this.title,
    required this.author,
    required this.published,
  });
  final String id;
  final String title;
  final String author;
  final DateTime published;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'author': author,
    'published': published.toUtc().toIso8601String(),
  };

  factory YoutubeSubscriptionVideo.fromJson(Map<String, Object?> json) {
    final String id = json['id'] as String;
    if (!_video.hasMatch(id)) throw const FormatException('Invalid video ID');
    return YoutubeSubscriptionVideo(
      id: id,
      title: json['title'] as String,
      author: json['author'] as String,
      published: DateTime.parse(json['published'] as String).toUtc(),
    );
  }
}

@immutable
class YoutubeSubscriptionFeed {
  const YoutubeSubscriptionFeed({
    required this.url,
    required this.title,
    required this.videos,
  });

  /// 缓存按 ID 重建的规范地址，刷新不会再次获取频道主页。
  final String url;
  final String title;
  final List<YoutubeSubscriptionVideo> videos;

  Map<String, Object?> toJson() => <String, Object?>{
    'url': url,
    'title': title,
    'videos': videos.map((YoutubeSubscriptionVideo v) => v.toJson()).toList(),
  };

  factory YoutubeSubscriptionFeed.fromJson(Map<String, Object?> json) {
    final String url = json['url'] as String;
    final Uri target = _target(url);
    if (target.toString() != url || target.path != _path) {
      throw const FormatException('Non-canonical subscription URL');
    }
    return YoutubeSubscriptionFeed(
      url: url,
      title: json['title'] as String,
      videos: List<YoutubeSubscriptionVideo>.unmodifiable(
        (json['videos'] as List<Object?>)
            .take(_limit)
            .map(
              (Object? item) => YoutubeSubscriptionVideo.fromJson(
                item as Map<String, Object?>,
              ),
            ),
      ),
    );
  }

  /// 频道、@handle 或含 list 的播放列表分享链接。仅输入不合法时抛 [FormatException]；
  /// HTTP 状态错误、频道不存在、非预期响应抛 [YoutubeSubscriptionFeedException]；
  /// 超时抛 [TimeoutException]。
  static Future<YoutubeSubscriptionFeed> load(
    String input, {
    @visibleForTesting http.Client? transport,
    @visibleForTesting Duration timeout = const Duration(seconds: 25),
  }) async {
    final Uri target = _target(input.trim());
    final http.Client client =
        transport ??
        createAppHttpIoClient(connectionTimeout: kYoutubeConnectTimeout);
    try {
      return await _load(client, target).timeout(timeout);
    } on YoutubeSubscriptionFeedException {
      rethrow;
    } on TimeoutException {
      rethrow;
    } on FormatException {
      throw YoutubeSubscriptionFeedException(
        YoutubeSubscriptionFeedErrorKind.invalidResponse,
        'Invalid YouTube feed response',
        uri: target,
      );
    } on XmlException {
      throw YoutubeSubscriptionFeedException(
        YoutubeSubscriptionFeedErrorKind.invalidResponse,
        'Invalid YouTube feed XML',
        uri: target,
      );
    } finally {
      if (transport == null) client.close();
    }
  }
}

Uri _feed(String key, String? id) {
  if (id == null ||
      !(key == 'channel_id' ? _channel : _playlist).hasMatch(id)) {
    throw const FormatException('Invalid YouTube subscription ID');
  }
  return Uri.https(_host, _path, <String, String>{key: id});
}

/// 永远不直接请求用户输入、缓存或网页给出的地址。
Uri _target(String input) {
  if (_channel.hasMatch(input)) return _feed('channel_id', input);
  if (input.startsWith('@')) input = '$_host/$input';
  final Uri uri = Uri.parse(input.contains('://') ? input : 'https://$input');
  if (!const <String>{
        'youtube.com',
        _host,
        'm.youtube.com',
        'music.youtube.com',
        'youtu.be',
      }.contains(uri.host) ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      (uri.scheme != 'https' && uri.scheme != 'http')) {
    throw const FormatException('Expected a YouTube URL');
  }
  final Map<String, String> query = uri.queryParameters;
  if (uri.path == _path) {
    return query.containsKey('channel_id')
        ? _feed('channel_id', query['channel_id'])
        : _feed('playlist_id', query['playlist_id']);
  }
  if (query.containsKey('list')) return _feed('playlist_id', query['list']);
  final List<String> parts = uri.pathSegments;
  if (parts.length >= 2 && parts.first == 'channel') {
    return _feed('channel_id', parts[1]);
  }
  if (parts.isNotEmpty &&
      parts.first.startsWith('@') &&
      parts.first.length > 1) {
    return Uri(
      scheme: 'https',
      host: _host,
      pathSegments: <String>[parts.first],
    );
  }
  if (parts.length >= 2 &&
      const <String>{'c', 'user'}.contains(parts.first) &&
      parts[1].isNotEmpty) {
    return Uri(scheme: 'https', host: _host, pathSegments: parts.take(2));
  }
  throw const FormatException('Expected a YouTube channel or playlist');
}

YoutubeSubscriptionFeedErrorKind _classifyHttpStatus(int statusCode) {
  if ((statusCode >= 500 && statusCode <= 599) || statusCode == 429) {
    return YoutubeSubscriptionFeedErrorKind.serviceUnavailable;
  }
  if (statusCode == 408) {
    return YoutubeSubscriptionFeedErrorKind.timeout;
  }
  if (statusCode == 400 || statusCode == 404 || statusCode == 410) {
    return YoutubeSubscriptionFeedErrorKind.invalidLink;
  }
  return YoutubeSubscriptionFeedErrorKind.invalidResponse;
}

Future<String> _fetch(http.Client client, Uri uri) async {
  final http.Request request = http.Request('GET', uri)
    ..followRedirects = false
    ..headers['User-Agent'] = kYoutubeStreamReplayUserAgent;
  final http.StreamedResponse response = await client.send(request);
  if (response.statusCode != 200) {
    await response.stream.listen(null).cancel();
    throw YoutubeSubscriptionFeedException(
      _classifyHttpStatus(response.statusCode),
      'YouTube HTTP ${response.statusCode}',
      uri: uri,
      statusCode: response.statusCode,
    );
  }
  final int maxBytes = uri.path == _path ? 1024 * 1024 : 4 * 1024 * 1024;
  return utf8.decode(await readBoundedBytes(response.stream, maxBytes));
}

Future<YoutubeSubscriptionFeed> _load(http.Client client, Uri uri) async {
  final Uri feed = uri.path == _path
      ? uri
      : await _resolvePage(uri, await _fetch(client, uri));
  return _parseFeed(feed, await _fetch(client, feed));
}

Future<Uri> _resolvePage(Uri pageUri, String body) => runIsolateWithRoots(() {
  final Document document = html.parse(body);
  final String? id = document
      .querySelector('meta[itemprop="channelId"]')
      ?.attributes['content'];
  if (id != null) return _feed('channel_id', id);
  final String? link =
      document
          .querySelector('link[type="application/rss+xml"]')
          ?.attributes['href'] ??
      document.querySelector('link[rel="canonical"]')?.attributes['href'];
  if (link != null) {
    final Uri target = _target(Uri.https(_host, '/').resolve(link).toString());
    if (target.path == _path &&
        target.queryParameters.containsKey('channel_id')) {
      return target;
    }
    throw const FormatException('Unexpected channel feed link');
  }
  throw YoutubeSubscriptionFeedException(
    YoutubeSubscriptionFeedErrorKind.invalidLink,
    'Missing channel metadata',
    uri: pageUri,
  );
});

XmlElement? _child(XmlElement node, String name, [String ns = _atom]) => node
    .childElements
    .where((XmlElement e) => e.name.local == name && e.name.namespaceUri == ns)
    .firstOrNull;
String _text(XmlElement node, String name, [String ns = _atom]) =>
    _child(node, name, ns)?.innerText.trim() ?? '';

Future<YoutubeSubscriptionFeed> _parseFeed(
  Uri url,
  String body,
) => runIsolateWithRoots(() {
  if (body.contains('<!DOCTYPE')) throw const FormatException('Unexpected DTD');
  final XmlElement root = XmlDocument.parse(body).rootElement;
  final String title = _text(root, 'title');
  if (root.name.local != 'feed' ||
      root.name.namespaceUri != _atom ||
      title.isEmpty) {
    throw const FormatException('Expected an Atom feed');
  }
  final String? channel = url.queryParameters['channel_id'];
  // YouTube 根节点的 yt:channelId 可省略 UC 前缀；条目和规范 URL 使用完整 ID。
  if (channel != null) {
    final String id = _text(root, 'channelId', _yt);
    if (id != channel && 'UC$id' != channel) {
      throw const FormatException('Unexpected channel');
    }
  }
  final List<YoutubeSubscriptionVideo> videos = <YoutubeSubscriptionVideo>[];
  final Set<String> seen = <String>{};
  for (final XmlElement entry in root.childElements) {
    if (entry.name.local != 'entry' || entry.name.namespaceUri != _atom) {
      continue;
    }
    final String id = _text(entry, 'videoId', _yt);
    final String label = _text(entry, 'title');
    final DateTime? date = DateTime.tryParse(_text(entry, 'published'));
    if (!_video.hasMatch(id) || label.isEmpty || date == null || !date.isUtc) {
      throw const FormatException('Invalid YouTube video entry');
    }
    if (!seen.add(id)) continue;
    final XmlElement? author =
        _child(entry, 'author') ?? _child(root, 'author');
    videos.add(
      YoutubeSubscriptionVideo(
        id: id,
        title: label,
        author: author == null ? title : _text(author, 'name'),
        published: date,
      ),
    );
  }
  videos.sort(
    (YoutubeSubscriptionVideo a, YoutubeSubscriptionVideo b) =>
        b.published.compareTo(a.published),
  );
  return YoutubeSubscriptionFeed(
    url: url.toString(),
    title: title,
    videos: List<YoutubeSubscriptionVideo>.unmodifiable(videos.take(_limit)),
  );
});
