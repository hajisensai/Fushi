/// 本机已经裁决过的合集墓碑（BUG-6803），设备本地、按 [SyncChannelScope] 分账。
///
/// 合集同步拿「对端发布戳 vs 本机基线」判墓碑新旧，但两者不是同一刻、同一只钟：基线是
/// 本轮读远端**之前**的本机时刻，互联 host 的发布戳是它**收到**清单时的 host 时刻。本机
/// 刚发布（或刚收下）的墓碑因此总晚于基线，用户随后加回成员 / 重建合集，下一轮就被
/// 自己那条墓碑再删一次。加回时本地墓碑行已清掉，认不出来，所以单独记下。
///
/// 不能改成把基线推到对端的戳：别的设备在同一轮之间送进来的墓碑会被一起跳过。
library;

import 'dart:convert';

import 'package:fushi_engine/sync/sync_channel_scope.dart';

/// 一条墓碑的身份（wire 键域）。同一成员再次移出时 [removedAt] 不同，是另一条墓碑。
/// 合集级删除的 mediaType / entryKey 是 `FushiDatabase.collectionTombstoneSentinel`。
typedef CollectionTombstoneId = ({
  String name,
  String collectionType,
  String mediaType,
  String entryKey,
  int removedAt,
});

/// 偏好键族前缀（设备本地、按通道分槽）。
const String kCollectionSettledTombstonesPrefPrefix =
    'sync_collections_settled_tombstones__';

/// 通道 [scope] 的账存在哪个偏好键。
String collectionSettledTombstonesPrefKey(SyncChannelScope scope) =>
    '$kCollectionSettledTombstonesPrefPrefix${scope.id}';

/// 存成偏好的字符串：每条 `[合集名, 类型, 媒体种类, 成员键, 移出时刻]`。
String encodeSettledTombstones(Set<CollectionTombstoneId> settled) =>
    jsonEncode(<Object?>[
      for (final CollectionTombstoneId t in settled)
        <Object?>[
          t.name,
          t.collectionType,
          t.mediaType,
          t.entryKey,
          t.removedAt,
        ],
    ]);

/// [encodeSettledTombstones] 的逆；没有或读坏了 = 空账（退回只按时间戳裁决）。
Set<CollectionTombstoneId> decodeSettledTombstones(String raw) {
  if (raw.isEmpty) return const <CollectionTombstoneId>{};
  final Object? json;
  try {
    json = jsonDecode(raw);
  } on FormatException {
    return const <CollectionTombstoneId>{};
  }
  return <CollectionTombstoneId>{
    if (json case final List<Object?> rows)
      for (final Object? row in rows)
        if (row case [
          final String name,
          final String collectionType,
          final String mediaType,
          final String entryKey,
          final int removedAt,
        ])
          (
            name: name,
            collectionType: collectionType,
            mediaType: mediaType,
            entryKey: entryKey,
            removedAt: removedAt,
          ),
  };
}
