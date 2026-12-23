/// 互联 host 的「作品资料清单」（`GET /api/library/metadata`）：整批装载、组装成
/// wire 条目、编码成报文体。
///
/// 读库、组装、`jsonEncode` 都在后台所有者 isolate 里做（与合集 / 标签清单同一个
/// [AggregateSyncOwner]，见 `host_manifest_bodies.dart`）：app 当 host 时 HTTP 服务与
/// UI 同一个 isolate，一百多部作品的资料是十几 MB JSON，在那边组装编码就是界面卡顿。
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_locked_fields.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataWork;
import 'package:fushi_engine/media/video/metadata/video_metadata_work_loader.dart';
import 'package:fushi_engine/sync/aggregate_sync_owner.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_engine/sync/video_metadata_work_target.dart';
import 'package:meta/meta.dart' show visibleForTesting;

/// 一批作品行的 wire 条目，连同因行损坏（mediaType 非法）而跳过的错误。
typedef VideoMetadataEntries = ({
  List<VideoMetadataWorkEntry> entries,
  List<StateError> damaged,
});

/// 仅供测试：组装一批 wire 条目时调一次。静态字段每个 isolate 各一份：测试在调用方设
/// 上它，后台所有者里那份仍是 null，记下的就是「落在调用方的组装」。
@visibleForTesting
void Function()? debugVideoMetadataEntriesHook;

/// 作品行 → wire 条目，保持 [rows] 的顺序。键解析不到（悬空合集 / 无 bookUid）、还没
/// 刮削（无可用身份的骨架）的静默跳过；行损坏的跳过并交回错误由调用方记日志，不让
/// 整份清单 500。
Future<VideoMetadataEntries> videoMetadataEntriesOf(
  FushiDatabase db,
  List<VideoMetadataWorkRow> rows,
) async {
  debugVideoMetadataEntriesHook?.call();
  final Map<int, VideoMetadataWorkKey> keys = await metadataWorkKeysOf(
    db,
    rows,
  );
  final List<VideoMetadataWorkEntry> entries = <VideoMetadataWorkEntry>[];
  final List<StateError> damaged = <StateError>[];
  for (final VideoMetadataWorkLoad load in await loadVideoMetadataWorks(
    db,
    <VideoMetadataWorkRow>[
      for (final VideoMetadataWorkRow row in rows)
        if (keys.containsKey(row.id)) row,
    ],
  )) {
    damaged.addAll(<StateError>[?load.damaged]);
    if (load.work case final VideoMetadataWork work) {
      entries.add(
        VideoMetadataWorkEntry(
          key: keys[load.row.id]!,
          updatedAt: load.row.updatedAt,
          lockedFields: <String>[
            for (final VideoMetadataLockableField field in parseLockedFields(
              load.row.lockedFields,
            ))
              field.name,
          ],
          lookup: load.lookup,
          work: work,
        ),
      );
    }
  }
  return (entries: entries, damaged: damaged);
}

/// 编码好的 `{"works": […]}` 报文体（UTF-8 JSON）与损坏行的错误——错误日志是宿主
/// isolate 的装配，后台没有，由调用方记。
typedef EncodedVideoMetadata = ({
  TransferableTypedData bytes,
  List<StateError> damaged,
});

/// 在后台所有者里编码作品资料清单：[since] 非 null 只要 `updatedAt > since` 的，
/// [bookUid] 非 null 只要该视频自己的作品。
AggregateOwnerCommand<EncodedVideoMetadata> encodeVideoMetadataListingCommand({
  int? since,
  String? bookUid,
}) => (AggregateOwnerContext context) async {
  final FushiDatabase db = context.db;
  final List<VideoMetadataWorkRow> rows = bookUid == null
      ? await db.getAllVideoMetadataWorks()
      : <VideoMetadataWorkRow>[?await db.getVideoMetadataWorkByBook(bookUid)];
  return _encodeWorks(db, <VideoMetadataWorkRow>[
    for (final VideoMetadataWorkRow row in rows)
      if (since == null || row.updatedAt > since) row,
  ]);
};

/// 同 [encodeVideoMetadataListingCommand]，只编码 [keys] 这几部。
AggregateOwnerCommand<EncodedVideoMetadata> encodeVideoMetadataByKeysCommand(
  List<VideoMetadataWorkKey> keys,
) => (AggregateOwnerContext context) async {
  final FushiDatabase db = context.db;
  return _encodeWorks(
    db,
    (await videoMetadataWorksByKeys(db, keys)).values.toList(),
  );
};

Future<EncodedVideoMetadata> _encodeWorks(
  FushiDatabase db,
  List<VideoMetadataWorkRow> rows,
) async {
  final VideoMetadataEntries listing = await videoMetadataEntriesOf(db, rows);
  final Uint8List bytes = utf8.encode(
    jsonEncode(<String, Object?>{
      'works': <Object?>[
        for (final VideoMetadataWorkEntry entry in listing.entries)
          entry.toJson(),
      ],
    }),
  );
  return (
    bytes: TransferableTypedData.fromList(<TypedData>[bytes]),
    damaged: listing.damaged,
  );
}
