/// 通知的**跨设备标识**（反馈 Zb7o3jYFLb）：配对设备之间同步已读 / 清除状态时，「这是
/// 不是同一条通知」只由这里回答。
///
/// `update_feed_entries.entry_id` 只在本机稳定（番剧的带着本机自增的合集 id），所以另有这
/// 一套标识；它从条目已有的列派生，不另存一列，旧条目同样算得出。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_core/fushi_core.dart' show UpdateFeedEntryRow;

import 'package:fushi_engine/updates/update_feed_kind.dart';

/// `detailJson` 里装「作品的外部身份 + 季 / 集」的键（[noticeEpisodeWork]）。
const String kNoticeDetailWorkKey = 'work';

/// 番剧新集条目的作品身份：元数据源 [provider] 里的条目 [externalId] 的第 [season] 季第
/// [episode] 集。两台设备各自从不同的发布组下到同一集时文件名不同、视频 uid 也就不同，
/// 只有这个身份对得上。不完整（没对上元数据、认不出集号）返回 null，退回只按视频 uid 认。
Map<String, Object?>? noticeEpisodeWork({
  required String? provider,
  required String? externalId,
  required int? season,
  required int? episode,
}) =>
    provider == null ||
        provider.isEmpty ||
        externalId == null ||
        externalId.isEmpty ||
        episode == null
    ? null
    : <String, Object?>{
        'provider': provider,
        'id': externalId,
        'season': season ?? 1,
        'episode': episode,
      };

/// 一条通知的跨设备标识；空 = 这条通知只属于本机（[NoticeSyncScope.deviceLocal]），不参与
/// 同步。
///
/// 可以有多个：任何一个对上就是同一条。每个都是「域 + 身份」的定长摘要——账本与清单里不
/// 出现作品名、文件名（它们会随诊断导出、也会经过用户的云盘）。
///
/// 对 [UpdateFeedKind] 穷举：新增一个域不在这里写出标识就编不过。
List<String> noticeSyncKeys({
  required UpdateFeedKind kind,
  required String targetKey,
  String? detailJson,
}) {
  if (kind.syncScope == NoticeSyncScope.deviceLocal) return const <String>[];
  final List<String> identities = switch (kind) {
    UpdateFeedKind.videoEpisode => <String>[
      'uid|${videoEpisodeUidOf(targetKey)}',
      ?_episodeWorkIdentity(detailJson),
    ],
    // 书键由源身份摘要而来、章键是源内章节身份，本来就与设备无关。
    UpdateFeedKind.mangaChapter => <String>[targetKey],
    UpdateFeedKind.mangaExtension ||
    UpdateFeedKind.animeExtension ||
    UpdateFeedKind.novelExtension => switch (extensionAutoUpdateOutcomeOf(
      targetKey,
    )?.syncScope) {
      NoticeSyncScope.deviceLocal => const <String>[],
      NoticeSyncScope.shared || null => <String>[targetKey],
    },
    UpdateFeedKind.appRelease => <String>[targetKey],
  };
  return <String>[
    for (final String identity in identities)
      _digest('${kind.dbValue}|$identity'),
  ];
}

/// 一行条目的跨设备标识（认不出的域 = 空）。
List<String> noticeSyncKeysOfRow(UpdateFeedEntryRow row) {
  final UpdateFeedKind? kind = UpdateFeedKind.fromDbValue(row.kind);
  return kind == null
      ? const <String>[]
      : noticeSyncKeys(
          kind: kind,
          targetKey: row.targetKey,
          detailJson: row.detailJson,
        );
}

/// 一条通知在本机账本里的键：能同步的就是 [noticeSyncKeys]；只属于本机的给一个本机键
/// （带前缀，[isNoticeSyncKey] 不认，所以进不了同步清单）。
List<String> noticeLedgerKeys({
  required UpdateFeedKind kind,
  required String targetKey,
  String? detailJson,
}) {
  final List<String> shared = noticeSyncKeys(
    kind: kind,
    targetKey: targetKey,
    detailJson: detailJson,
  );
  return shared.isNotEmpty
      ? shared
      : <String>['local:${_digest('${kind.dbValue}|$targetKey')}'];
}

/// 一行条目在本机账本里的键（认不出的域 = 空）。
List<String> noticeLedgerKeysOfRow(UpdateFeedEntryRow row) {
  final UpdateFeedKind? kind = UpdateFeedKind.fromDbValue(row.kind);
  return kind == null
      ? const <String>[]
      : noticeLedgerKeys(
          kind: kind,
          targetKey: row.targetKey,
          detailJson: row.detailJson,
        );
}

/// [value] 的形状是不是一个标识（对端送来的键先过它）。
bool isNoticeSyncKey(String value) => _keyPattern.hasMatch(value);

final RegExp _keyPattern = RegExp(r'^[A-Za-z0-9_-]{22}$');

/// SHA-256 的前 16 字节，base64url 不补位（22 个字符）。
String _digest(String identity) => base64Url
    .encode(sha256.convert(utf8.encode(identity)).bytes.sublist(0, 16))
    .substring(0, 22);

String? _episodeWorkIdentity(String? detailJson) {
  if (detailJson == null || detailJson.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(detailJson);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final Object? work = decoded[kNoticeDetailWorkKey];
  if (work is! Map) return null;
  final Object? provider = work['provider'];
  final Object? id = work['id'];
  final Object? season = work['season'];
  final Object? episode = work['episode'];
  if (provider is! String || id is! String) return null;
  if (season is! int || episode is! int) return null;
  return 'work|${jsonEncode(<Object>[provider, id, season, episode])}';
}
