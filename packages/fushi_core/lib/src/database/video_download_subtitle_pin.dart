/// 下载任务 / 订阅的「字幕条目钉选」持久意图（v185，拍板台 `design-b3-n1-jimaku-pin`
/// 选 a）。
///
/// 用户在番剧选种对话框里手选了某个字幕来源的**条目**（Jimaku 条目，BUG-896 的手动重搜
/// 入口）和语言：管线字幕阶段只在这个条目里按包内真实文件名对位，不再按作品身份模糊
/// 搜。没有钉选（列为 NULL）= 走全局字幕语言 + 作品身份自动匹配。
///
/// 落库是一列 JSON（`video_download_jobs.subtitle_pin_json` /
/// `video_download_subscriptions.subtitle_pin_json`），读写只经 [VideoDownloadSubtitlePin]：
/// 来源与条目 id 要么一起有、要么都没有，类型上拆不开；语言可空——用户在对话框里选的是
/// 「全部语言」时只钉条目，语言照全局字幕语言走。
library;

import 'dart:convert';

import 'package:drift/drift.dart' show TypeConverter;
import 'package:meta/meta.dart' show immutable;

/// 可钉选条目的字幕来源（封闭集合；[stored] 是落库值，冻结）。
enum VideoSubtitlePinProvider {
  /// Jimaku（`jimaku.cc`）：条目 = Jimaku entry id。
  jimaku('jimaku');

  const VideoSubtitlePinProvider(this.stored);

  /// 落库值（冻结）。
  final String stored;

  /// 落库值 → 来源；不认识的值为 null。
  static VideoSubtitlePinProvider? fromStored(String value) {
    for (final VideoSubtitlePinProvider p in values) {
      if (p.stored == value) return p;
    }
    return null;
  }
}

/// 一条字幕条目钉选（见库文档）。
@immutable
final class VideoDownloadSubtitlePin {
  /// [entryId] 去首尾空白后不得为空；[language] 去空白后为空等于没钉语言（null）。
  VideoDownloadSubtitlePin({
    required this.provider,
    required String entryId,
    String? language,
  }) : entryId = entryId.trim(),
       language = _nonEmpty(language) {
    if (this.entryId.isEmpty) {
      throw ArgumentError.value(entryId, 'entryId', 'must not be empty');
    }
  }

  static String? _nonEmpty(String? value) {
    final String trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  /// 字幕来源。
  final VideoSubtitlePinProvider provider;

  /// 来源侧的条目 id（Jimaku entry id 的十进制文本）。
  final String entryId;

  /// 用户选的字幕语言（与全局字幕语言同一套语言码）；null = 没钉语言（对话框里选的是
  /// 「全部」），字幕阶段照全局字幕语言搜。
  final String? language;

  /// 落库 JSON 形态。
  Map<String, Object?> toJson() => <String, Object?>{
    'provider': provider.stored,
    'entryId': entryId,
    if (language != null) 'language': language,
  };

  /// 从落库 JSON 读；形态不对（缺来源 / 条目、来源不认识、条目为空、语言不是字符串）为
  /// null。语言缺省或空串读成「没钉语言」。
  static VideoDownloadSubtitlePin? tryFromJson(Object? json) {
    if (json is! Map) return null;
    final Object? provider = json['provider'];
    final Object? entryId = json['entryId'];
    final Object? language = json['language'];
    if (provider is! String ||
        entryId is! String ||
        (language != null && language is! String)) {
      return null;
    }
    final VideoSubtitlePinProvider? p = VideoSubtitlePinProvider.fromStored(
      provider,
    );
    if (p == null || entryId.trim().isEmpty) return null;
    return VideoDownloadSubtitlePin(
      provider: p,
      entryId: entryId,
      language: language as String?,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is VideoDownloadSubtitlePin &&
      other.provider == provider &&
      other.entryId == entryId &&
      other.language == language;

  @override
  int get hashCode =>
      Object.hash(VideoDownloadSubtitlePin, provider, entryId, language);

  @override
  String toString() =>
      'VideoDownloadSubtitlePin(${provider.stored}:$entryId, ${language ?? '*'})';
}

/// `subtitle_pin_json` 列的转换器。库里的值读不出合法钉选（手改坏的 JSON、未来版本写的
/// 不认识的来源）时读成 null——等于「没有钉选」，任务照常按全局语言自动匹配，不因一列
/// 坏值整行读不出。
final class VideoDownloadSubtitlePinConverter
    extends TypeConverter<VideoDownloadSubtitlePin?, String?> {
  /// 见类文档。
  const VideoDownloadSubtitlePinConverter();

  @override
  VideoDownloadSubtitlePin? fromSql(String? fromDb) =>
      fromDb == null ? null : decode(fromDb);

  @override
  String? toSql(VideoDownloadSubtitlePin? value) =>
      value == null ? null : jsonEncode(value.toJson());

  /// 宽松读：读不出为 null（见类文档）。
  static VideoDownloadSubtitlePin? decode(String fromDb) {
    try {
      return VideoDownloadSubtitlePin.tryFromJson(jsonDecode(fromDb));
    } on FormatException {
      return null;
    }
  }
}
