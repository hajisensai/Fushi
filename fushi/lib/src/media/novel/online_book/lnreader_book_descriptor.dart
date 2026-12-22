import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fushi_engine/sync/online_novel_book.dart';

/// 章节条目。
@immutable
class LnReaderChapter {
  const LnReaderChapter({
    required this.name,
    required this.path,
    this.chapterNumber,
    this.releaseTime,
    this.page,
  });

  factory LnReaderChapter.fromJson(Map<Object?, Object?> json) =>
      LnReaderChapter(
        name: (json['name'] ?? '').toString(),
        path: (json['path'] ?? '').toString(),
        chapterNumber: (json['chapterNumber'] as num?)?.toDouble(),
        releaseTime: lnReaderOptionalString(json['releaseTime']),
        page: lnReaderOptionalString(json['page']),
      );

  final String name;
  final String path;
  final double? chapterNumber;
  final String? releaseTime;
  final String? page;
}

String? lnReaderOptionalString(Object? value) {
  if (value == null) return null;
  final String text = value.toString().trim();
  return text.isEmpty ? null : text;
}

/// 在线小说书的重启安全描述符，存在 `EpubBooks.sourceMetadata`。
///
/// 在线阅读不另起数据模型：作品第一次在线打开时建成一本**全章占位**的普通
/// EPUB（章节标题、目录、封面齐全，正文是占位页）进书架，阅读器开到哪一章，
/// 那一章才经插件取正文写回解压树（`LnReaderOnlineChapterLoader`）。所以阅读
/// 位置、查词、制卡、统计、同步全部复用普通书的链路，与在线漫画「点章节即入库」
/// 同一个形态。
///
/// 描述符只含插件 id、作品路径、章节路径 / 标题，以及作品页头部要画的简介 /
/// 作者 / 状态 / 类型标签（**不含** cookie / 请求头）。头部字段让已上架作品的
/// 作品页在源站详情回来之前就画出完整头部，详情回来时章节列表不再整体下移
/// （拍板台 design-nmv-novel-header-shift 选 a）。它们是可选键：这几个键出现
/// 之前建的书没有它们，下一次取到源站详情时补上（`LnReaderOnlineLibrary.refreshDetails`）。
@immutable
class LnReaderOnlineBookDescriptor {
  const LnReaderOnlineBookDescriptor({
    required this.pluginId,
    required this.novelPath,
    required this.chapters,
    this.details = LnReaderNovelDetails.empty,
  });

  static const String marker = kLnReaderOnlineBookMarker;
  static const int version = 1;

  final String pluginId;
  final String novelPath;

  /// 章节按 spine 顺序：第 i 项就是 `OEBPS/chapter-(i+1).xhtml`。
  final List<LnReaderChapter> chapters;

  /// 上次从源站取到的作品头部信息。
  final LnReaderNovelDetails details;

  bool isNovel(String otherPluginId, String otherNovelPath) =>
      pluginId == otherPluginId && novelPath == otherNovelPath;

  String encode() => jsonEncode(<String, Object?>{
    'type': marker,
    'version': version,
    'pluginId': pluginId,
    'novelPath': novelPath,
    'chapters': <Map<String, String>>[
      for (final LnReaderChapter chapter in chapters)
        <String, String>{'path': chapter.path, 'name': chapter.name},
    ],
    ...details.toJson(),
  });

  /// 换掉头部信息，章节列表（= 解压树的 spine）原样保留。
  LnReaderOnlineBookDescriptor withDetails(LnReaderNovelDetails next) =>
      LnReaderOnlineBookDescriptor(
        pluginId: pluginId,
        novelPath: novelPath,
        chapters: chapters,
        details: next,
      );

  /// 不是在线小说描述符（普通书 / 在线漫画 / 损坏）一律 null——描述符坏了只该
  /// 让这本书退化成普通书，不该让阅读器或书架炸。
  static LnReaderOnlineBookDescriptor? tryParse(String? value) {
    if (value == null || !value.contains(marker)) return null;
    try {
      final Object? decoded = jsonDecode(value);
      if (decoded is! Map<String, Object?>) return null;
      if (decoded['type'] != marker || decoded['version'] != version) {
        return null;
      }
      final String pluginId = (decoded['pluginId'] ?? '').toString();
      final String novelPath = (decoded['novelPath'] ?? '').toString();
      final Object? rawChapters = decoded['chapters'];
      if (pluginId.isEmpty || rawChapters is! List<Object?>) return null;
      return LnReaderOnlineBookDescriptor(
        pluginId: pluginId,
        novelPath: novelPath,
        chapters: <LnReaderChapter>[
          for (final Object? raw in rawChapters)
            if (raw is Map<String, Object?>)
              LnReaderChapter(
                name: (raw['name'] ?? '').toString(),
                path: (raw['path'] ?? '').toString(),
              ),
        ],
        details: LnReaderNovelDetails.fromJson(decoded),
      );
    } on FormatException {
      return null;
    }
  }
}

/// 作品页头部的源站信息（简介 / 作者 / 状态 / 类型标签），原样存插件给的值
/// （简介可能是 HTML 片段，显示时再 `stripLnReaderHtml`）。
@immutable
class LnReaderNovelDetails {
  const LnReaderNovelDetails({
    this.summary,
    this.author,
    this.status,
    this.genres,
  });

  factory LnReaderNovelDetails.fromJson(Map<String, Object?> json) =>
      LnReaderNovelDetails(
        summary: _optionalText(json['summary']),
        author: _optionalText(json['author']),
        status: _optionalText(json['status']),
        genres: _optionalText(json['genres']),
      );

  static const LnReaderNovelDetails empty = LnReaderNovelDetails();

  final String? summary;
  final String? author;
  final String? status;
  final String? genres;

  /// 只写有值的键：没取到的字段不占描述符。
  Map<String, String> toJson() => <String, String>{
    if (summary != null) 'summary': summary!,
    if (author != null) 'author': author!,
    if (status != null) 'status': status!,
    if (genres != null) 'genres': genres!,
  };

  @override
  bool operator ==(Object other) =>
      other is LnReaderNovelDetails &&
      other.summary == summary &&
      other.author == author &&
      other.status == status &&
      other.genres == genres;

  @override
  int get hashCode => Object.hash(summary, author, status, genres);

  static String? _optionalText(Object? value) =>
      value is String && value.isNotEmpty ? value : null;
}
