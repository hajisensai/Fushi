import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart' show MangaOnlineSourceRow;

/// 同一扩展、同名的一组源——一般是同一站点的多个语言版本（E-Hentai 一个扩展
/// 出几十个语言源）。列表里合成一行显示（1PKqUbCed7，用户 2026-10-23 拍板）；
/// 数据层仍是一源一行（启停 / 置顶 / 排序 / 偏好都按源存），这里只改显示。
@immutable
class MihonSourceGroup {
  const MihonSourceGroup(this.members);

  /// 组内成员，保持源列表里的先后顺序；至少一个。
  final List<MangaOnlineSourceRow> members;

  /// 代表行：组的名称、置顶态、行 key 都取它。
  MangaOnlineSourceRow get lead => members.first;

  /// 多于一个语言版本。
  bool get isMulti => members.length > 1;

  /// 组开关：任一成员启用即视为开。
  bool get enabled =>
      members.any((MangaOnlineSourceRow source) => source.enabled);

  bool get pinned => lead.pinned;

  /// 已启用的成员；一个都没启用时返回全部（点进去仍可选语言浏览）。
  List<MangaOnlineSourceRow> get openable {
    final List<MangaOnlineSourceRow> on = <MangaOnlineSourceRow>[
      for (final MangaOnlineSourceRow source in members)
        if (source.enabled) source,
    ];
    return on.isEmpty ? members : on;
  }
}

/// 按「扩展包 + 名称（不分大小写、去首尾空白）」把源合组，组序取每组第一次出现
/// 的位置、组内保持原顺序。不同扩展的同名源不会被合在一起。
List<MihonSourceGroup> groupMihonSources(List<MangaOnlineSourceRow> rows) {
  final Map<String, List<MangaOnlineSourceRow>> byKey =
      <String, List<MangaOnlineSourceRow>>{};
  for (final MangaOnlineSourceRow row in rows) {
    final String key =
        '${row.extensionPackage}\u0000${row.name.trim().toLowerCase()}';
    (byKey[key] ??= <MangaOnlineSourceRow>[]).add(row);
  }
  return <MihonSourceGroup>[
    for (final List<MangaOnlineSourceRow> members in byKey.values)
      MihonSourceGroup(List<MangaOnlineSourceRow>.unmodifiable(members)),
  ];
}

/// 一个源在宿主里的身份：同一扩展包可提供多个源。列表行 key、
/// `OnlineSourceAttentionBoard` 都用它。
String mihonSourceKey(MangaOnlineSourceRow source) =>
    '${source.extensionPackage}#${source.sourceId}';
