/// YouTube 视频搜索的应答解析（请求在 `youtube_source_resolver.dart` 的 `searchYoutubeVideos`）。
///
/// 不用 youtube_explode 的 `search`：它从搜索网页里抠 JSON，再把界面上的发布时间文字当数据
/// 解析，YouTube 把「Streamed 2 years ago」缩写成「Streamed 2y ago」后，结果里只要有一条直播
/// 回放整次搜索就抛 FormatException（上游 #392）。这里只读候选要用的字段，读不懂的条目跳过。
library;

/// YouTube 搜索的一条结果（音乐 MV 在线绑定用，音乐方案 §8.3 第 3 条）。只是候选：
/// 调用方按置信度筛、用户确认后才绑定。
class YoutubeSearchHit {
  const YoutubeSearchHit({
    required this.videoId,
    required this.title,
    required this.channelName,
    required this.channelId,
    this.duration,
  });

  final String videoId;
  final String title;
  final String channelName;
  final String channelId;
  final Duration? duration;

  String get url => 'https://www.youtube.com/watch?v=$videoId';
}

/// innertube 搜索「类型：视频」的筛选参数。
const String kYoutubeSearchVideosOnlyParams = 'EgIQAQ==';

/// 纯函数：innertube `search` 应答 → 视频结果，按页面顺序。应答里没有结果区（接口改版 /
/// 被拒）抛 [FormatException]，与「搜到 0 条」区分开。
List<YoutubeSearchHit> parseYoutubeSearchResponse(Map<String, dynamic> json) {
  final Object? sections = _at(json, <Object>[
    'contents',
    'twoColumnSearchResultsRenderer',
    'primaryContents',
    'sectionListRenderer',
    'contents',
  ]);
  if (sections is! List<Object?>) {
    throw const FormatException('youtube search: no result section');
  }
  final List<YoutubeSearchHit> hits = <YoutubeSearchHit>[];
  for (final Object? section in sections) {
    final Object? items = _at(section, <Object>[
      'itemSectionRenderer',
      'contents',
    ]);
    if (items is! List<Object?>) continue;
    for (final Object? item in items) {
      final YoutubeSearchHit? hit = _hit(_at(item, <Object>['videoRenderer']));
      if (hit != null) hits.add(hit);
    }
  }
  return hits;
}

YoutubeSearchHit? _hit(Object? renderer) {
  final Object? id = _at(renderer, <Object>['videoId']);
  final String title = _runs(_at(renderer, <Object>['title', 'runs']));
  if (id is! String || id.isEmpty || title.isEmpty) return null;
  final Object? owner = _at(renderer, <Object>['ownerText', 'runs']);
  return YoutubeSearchHit(
    videoId: id,
    title: title,
    channelName: _runs(owner),
    channelId:
        _firstBrowseId(_at(owner, <Object>[0, 'navigationEndpoint'])) ?? '',
    duration: _clock(_at(renderer, <Object>['lengthText', 'simpleText'])),
  );
}

/// 普通视频的频道直接挂在 `browseEndpoint` 上；多频道合作视频点开是频道列表对话框，
/// 第一个频道是上传者。
String? _firstBrowseId(Object? node) {
  if (node is Map<String, Object?>) {
    final Object? id = _at(node, <Object>['browseEndpoint', 'browseId']);
    if (id is String && id.startsWith('UC')) return id;
    return _firstBrowseIdIn(node.values);
  }
  return node is List<Object?> ? _firstBrowseIdIn(node) : null;
}

String? _firstBrowseIdIn(Iterable<Object?> nodes) {
  for (final Object? node in nodes) {
    final String? id = _firstBrowseId(node);
    if (id != null) return id;
  }
  return null;
}

String _runs(Object? runs) => runs is List<Object?>
    ? runs.map((Object? r) => _at(r, <Object>['text']) ?? '').join()
    : '';

/// `3:46` / `11:53:45`；直播中没有时长。
Duration? _clock(Object? text) {
  if (text is! String) return null;
  int seconds = 0;
  for (final String part in text.split(':')) {
    final int? n = int.tryParse(part.trim());
    if (n == null) return null;
    seconds = seconds * 60 + n;
  }
  return Duration(seconds: seconds);
}

Object? _at(Object? node, List<Object> path) {
  Object? cur = node;
  for (final Object key in path) {
    if (key is int) {
      if (cur is! List<Object?> || key >= cur.length) return null;
      cur = cur[key];
    } else {
      if (cur is! Map<String, Object?>) return null;
      cur = cur[key];
    }
  }
  return cur;
}
