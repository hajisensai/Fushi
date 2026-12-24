/// 在线视频作品 / 剧集的数据形状：入库集的重开规格（`VideoBooks.streamSpecJson`）按它
/// 编解码，旧库里的条目在没有扩展宿主的平台上也要能读出封面与标题。
library;

import 'package:flutter/foundation.dart';

/// 源浏览网格里的一张卡：漫画作品与视频作品在网格上长得一样（封面 + 标题，
/// 以源内 `url` 为身份），浏览页按它渲染、按具体类型分派详情页。
abstract interface class MihonCatalogueEntry {
  String get url;
  String get title;
  String? get coverUrl;
}

/// Aniyomi 扩展的作品条目（sidecar `JAnime` / Android `SAnime` 桥接形状）。
///
/// 与 [MihonManga] 逐字段同构（上游两套模型本就是复制的），但刻意不共用一个类：
/// 视频侧的调用面（剧集/取流）不该拿到一个叫「manga」的类型，两边各自演进也不
/// 会互相牵连。
@immutable
class MihonAnime implements MihonCatalogueEntry {
  const MihonAnime({
    required this.url,
    required this.title,
    this.coverUrl,
    this.artist,
    this.author,
    this.description,
    this.genre,
    this.status = 0,
    this.initialized = false,
  });

  factory MihonAnime.fromJson(Map<String, Object?> json) => MihonAnime(
    url: json['url']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    coverUrl: (json['thumbnail_url'] ?? json['coverUrl'])?.toString(),
    artist: json['artist']?.toString(),
    author: json['author']?.toString(),
    description: json['description']?.toString(),
    genre: json['genre']?.toString(),
    status: extensionJsonInt(json['status']) ?? 0,
    initialized: json['initialized'] == true,
  );

  @override
  final String url;
  @override
  final String title;
  @override
  final String? coverUrl;
  final String? artist;
  final String? author;
  final String? description;
  final String? genre;
  final int status;
  final bool initialized;

  /// 同 [MihonManga.mergedWithDetails]：详情是增量，身份 `url` 只来自入参。
  MihonAnime mergedWithDetails(MihonAnime update) => MihonAnime(
    url: url,
    title: update.title.isNotEmpty ? update.title : title,
    coverUrl: update.coverUrl ?? coverUrl,
    artist: update.artist ?? artist,
    author: update.author ?? author,
    description: update.description ?? description,
    genre: update.genre ?? genre,
    status: update.status != 0 ? update.status : status,
    initialized: update.initialized || initialized,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'url': url,
    'title': title,
    'thumbnail_url': coverUrl,
    'artist': artist,
    'author': author,
    'description': description,
    'genre': genre,
    'status': status,
    'initialized': initialized,
  };
}

/// 一集（sidecar `JEpisode` / Android `SEpisode`）。`url` 是源内稳定身份。
@immutable
class MihonEpisode {
  const MihonEpisode({
    required this.url,
    required this.name,
    required this.uploadedAt,
    required this.number,
    this.scanlator,
  });

  factory MihonEpisode.fromJson(Map<String, Object?> json) => MihonEpisode(
    url: json['url']?.toString() ?? '',
    name: json['name']?.toString() ?? '',
    uploadedAt: extensionJsonInt(json['date_upload']) ?? 0,
    number: extensionJsonDouble(json['episode_number']) ?? 0,
    scanlator: json['scanlator']?.toString(),
  );

  final String url;
  final String name;
  final int uploadedAt;
  final double number;
  final String? scanlator;

  Map<String, Object?> toJson() => <String, Object?>{
    'url': url,
    'name': name,
    'date_upload': uploadedAt,
    'episode_number': number,
    'scanlator': scanlator,
  };
}

/// 扩展 / 源回包里的数字字段：值由第三方 Mihon 扩展自己填（`status` / `date_upload` /
/// `chapter_number` 等在 Mihon 的 SManga / SChapter 里本就是可选、各扩展填法不一），桥只是
/// 原样转交，不是我们的 wire 契约。真正可选的第三方字段：按型取，缺失或形状不符为 null，
/// 调用方按 Mihon 的缺省值（0 / -1）落。
int? extensionJsonInt(Object? v) => v is num ? v.toInt() : null;

/// 同 [extensionJsonInt]，取浮点。
double? extensionJsonDouble(Object? v) => v is num ? v.toDouble() : null;
