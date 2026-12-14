/// 订阅版本规则（`filterJson`）里「编辑订阅」管得着的几项：读出来、改回去。订阅编辑
/// 对话框与订阅操作的编辑 / 撤销（`sync/subscriptions/subscription_ops.dart`）共用这一份
/// 纯函数，规则的形状只在这里定。
library;

import 'dart:convert';

import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart'
    show kVideoSubscriptionTitleExcludeKey, kVideoSubscriptionTitleIncludeKey;

/// 订阅版本规则里 [key] 的值（字符串或字符串列表）拆成列表。
List<String> videoSubscriptionFilterValues(String rawJson, String key) {
  try {
    final Object? decoded = jsonDecode(rawJson);
    if (decoded is! Map) return const <String>[];
    final Object? value = decoded[key];
    if (value is String) {
      return value.trim().isEmpty ? const <String>[] : <String>[value.trim()];
    }
    if (value is List) {
      return <String>[
        for (final Object? v in value)
          if (v is String && v.trim().isNotEmpty) v.trim(),
      ];
    }
  } on FormatException {
    return const <String>[];
  }
  return const <String>[];
}

/// **纯函数**：只改版本规则里「编辑订阅」管得着的四项（字幕组 / 分辨率 / 标题包含 /
/// 标题排除），其余规则（strict、trusted、编码、语言、分类 …）原样保留。空列表 =
/// 去掉该项；null = 保留原始值及其形状；单值写字符串、多值写列表（与新建订阅时的形状一致）。
String editVideoSubscriptionFilterJson(
  String rawJson, {
  required List<String>? releaseGroups,
  required List<String>? resolutions,
  required List<String>? titleIncludes,
  required List<String>? titleExcludes,
}) {
  Map<String, Object?> filter;
  try {
    final Object? decoded = jsonDecode(rawJson);
    filter = decoded is Map
        ? Map<String, Object?>.from(decoded)
        : <String, Object?>{'strict': true};
  } on FormatException {
    filter = <String, Object?>{'strict': true};
  }
  void put(String key, List<String>? values) {
    if (values == null) return;
    if (values.isEmpty) {
      filter.remove(key);
    } else {
      filter[key] = values.length == 1 ? values.single : values;
    }
  }

  put('releaseGroup', releaseGroups);
  put('resolution', resolutions);
  put(kVideoSubscriptionTitleIncludeKey, titleIncludes);
  put(kVideoSubscriptionTitleExcludeKey, titleExcludes);
  return jsonEncode(filter);
}
