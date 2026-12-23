/// IPTV 频道阵列：IPTV 页与播放中选台共用的唯一读口。
///
/// 不另造存储：频道仍是频道列表导入写下的 `VideoBooks` 行（uid 落在
/// `video/iptv/` 命名空间），分组仍是那些 `playlist` 合集。这里只把它们读成
/// 「分组 → 频道」，两处消费方看到的分组、顺序、频道集合因此一致。
///
/// **直播 / 点播在这里分界**（[isLiveIptvChannel]）：同一份 M3U 里可能混着点播条目
/// （Xtream 的 `/movie/…/123.mp4`），它们有断点、有片尾、能看完，照旧按普通流媒体
/// 视频处理，不进频道阵列。
library;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart';
import 'package:fushi_engine/media/video/strm_file.dart'
    show isNetworkStreamUrl;

/// 有头有尾的媒体文件扩展名：频道列表里指向它们的条目是点播。`.ts` / `.flv` 不在
/// 内——直播 TS / HTTP-FLV 用的就是这两个。
const Set<String> _kVodFileExtensions = <String>{
  '3gp',
  'avi',
  'divx',
  'm2ts',
  'm4v',
  'mkv',
  'mov',
  'mp4',
  'mpeg',
  'mpg',
  'ogm',
  'rmvb',
  'webm',
  'wmv',
};

/// 纯函数：这一行是不是**直播频道**——由频道列表导入（uid 命名空间）、地址是网络流、
/// 且不指向一个点播文件。
///
/// 不看播放器报的时长：HLS 滑动窗口的直播会报出非零「时长」（窗口长度），按它判会把
/// 直播当成点播，存下一个下次早已滑出窗口的断点。
bool isLiveIptvChannel({required String bookUid, required String? url}) {
  if (!isIptvChannelBookUid(bookUid)) return false;
  final String address = (url ?? '').trim();
  if (!isNetworkStreamUrl(address)) return false;
  final Uri uri = Uri.parse(address);
  final String last = uri.path.split('/').last.toLowerCase();
  final int dot = last.lastIndexOf('.');
  return dot < 0 || !_kVodFileExtensions.contains(last.substring(dot + 1));
}

/// 一行视频的直播判定（[isLiveIptvChannel]）。
bool isLiveIptvBook(VideoBookRow row) =>
    isIptvChannelBookUid(row.bookUid) &&
    isLiveIptvChannel(
      bookUid: row.bookUid,
      url: rootRegistry.localPathOrEmpty(row.videoPath),
    );

/// 频道阵列里有没有东西变了：只认直播频道的行（按 uid 前缀，与
/// [loadIptvChannelLineup] 的取数条件一致）的展示字段（含「最近看过」的播放时刻）；播放
/// 别的视频时每秒一次的断点写入与阵列无关。
bool iptvChannelRowDiffers(VideoBookRow? before, VideoBookRow? after) {
  final String uid = (after ?? before)?.bookUid ?? '';
  return isIptvChannelBookUid(uid) && videoBookDisplayDiffers(before, after);
}

/// 一组频道：一个合集，或 [collection] 为 null 的「没有归组」。
final class IptvChannelLineupGroup {
  const IptvChannelLineupGroup({
    required this.collection,
    required this.channels,
  });

  final MediaCollectionRow? collection;
  final List<VideoBookRow> channels;

  int? get collectionId => collection?.id;
}

/// 频道在阵列里的位置。
typedef IptvLineupPosition = ({int group, int channel});

/// 全部直播频道，按分组。
final class IptvChannelLineup {
  const IptvChannelLineup(this.groups);

  final List<IptvChannelLineupGroup> groups;

  bool get isEmpty => groups.isEmpty;

  /// 去重后的频道（一个频道可以在几个合集里）。
  List<VideoBookRow> get channels {
    final Set<String> seen = <String>{};
    return <VideoBookRow>[
      for (final IptvChannelLineupGroup group in groups)
        for (final VideoBookRow row in group.channels)
          if (seen.add(row.bookUid)) row,
    ];
  }

  /// 最近看过的频道，新的在前（播放时刻由 `VideoProgressStore.recordLivePlay` 记）。
  List<VideoBookRow> recent({int limit = 12}) {
    final List<VideoBookRow> played =
        <VideoBookRow>[
          for (final VideoBookRow row in channels)
            if ((row.lastPlayedAt ?? 0) > 0) row,
        ]..sort(
          (VideoBookRow a, VideoBookRow b) => b.lastPlayedAt! - a.lastPlayedAt!,
        );
    return played.length <= limit ? played : played.sublist(0, limit);
  }

  /// [bookUid] 的位置；同一频道在几个组里时优先 [collectionId] 那一组（从哪个组打开就
  /// 在哪个组里切台）。不在阵列里回 null。
  IptvLineupPosition? positionOf(String bookUid, {int? collectionId}) {
    IptvLineupPosition? first;
    for (int g = 0; g < groups.length; g++) {
      final int c = groups[g].channels.indexWhere(
        (VideoBookRow row) => row.bookUid == bookUid,
      );
      if (c < 0) continue;
      final IptvLineupPosition at = (group: g, channel: c);
      if (collectionId != null && groups[g].collectionId == collectionId) {
        return at;
      }
      first ??= at;
    }
    return first;
  }
}

/// 从库里读出频道阵列。分组按合集排序（`sortOrder`, `id`）、组内按成员序；不在任何
/// 合集里的频道（用户删了合集但留下条目）收进末尾一个无合集的组。
///
/// [hidesVideo] / [hidesCollection]：上锁内容的可见性判据，由 app 侧给。藏起来的合集里
/// 的频道整个不出现——不会因为「可见分组里没有它」而漏到无归组那一组。
Future<IptvChannelLineup> loadIptvChannelLineup(
  FushiDatabase db, {
  bool Function(String bookUid)? hidesVideo,
  bool Function(int collectionId)? hidesCollection,
}) async {
  // 前缀是常量，不含 LIKE 通配符。
  const String pattern = '$kIptvChannelBookUidPrefix%';
  final List<VideoBookRow> rows =
      await (db.select(db.videoBookEntries)
            ..where((t) => t.bookUid.like(pattern))
            ..orderBy(<OrderClauseGenerator<VideoBookEntries>>[
              (t) => OrderingTerm(expression: t.title),
              (t) => OrderingTerm(expression: t.bookUid),
            ]))
          .get();
  final Map<String, VideoBookRow> live = <String, VideoBookRow>{
    for (final VideoBookRow row in rows)
      if (isLiveIptvBook(row) && !(hidesVideo?.call(row.bookUid) ?? false))
        row.bookUid: row,
  };
  if (live.isEmpty) {
    return const IptvChannelLineup(<IptvChannelLineupGroup>[]);
  }
  final List<MediaCollectionItemRow> items =
      await (db.select(db.mediaCollectionItems)
            ..where(
              (t) =>
                  t.mediaType.equals(MediaKind.video.dbValue) &
                  t.entryKey.like(pattern),
            )
            ..orderBy(<OrderClauseGenerator<$MediaCollectionItemsTable>>[
              (t) => OrderingTerm(expression: t.sortIndex),
              (t) => OrderingTerm(expression: t.entryKey),
            ]))
          .get();
  final Map<int, List<VideoBookRow>> members = <int, List<VideoBookRow>>{};
  final Set<String> grouped = <String>{};
  for (final MediaCollectionItemRow item in items) {
    grouped.add(item.entryKey);
    final VideoBookRow? row = live[item.entryKey];
    if (row != null) {
      (members[item.collectionId] ??= <VideoBookRow>[]).add(row);
    }
  }
  final List<VideoBookRow> loose = <VideoBookRow>[
    for (final VideoBookRow row in live.values)
      if (!grouped.contains(row.bookUid)) row,
  ];
  return IptvChannelLineup(<IptvChannelLineupGroup>[
    for (final MediaCollectionRow collection
        in await db.getAllMediaCollections())
      if (members[collection.id] case final List<VideoBookRow> channels
          when !(hidesCollection?.call(collection.id) ?? false))
        IptvChannelLineupGroup(collection: collection, channels: channels),
    if (loose.isNotEmpty)
      IptvChannelLineupGroup(collection: null, channels: loose),
  ]);
}

/// 纯函数：上一台 / 下一台。频道没有「最后一集」：在 [length] 个频道里首尾相接地走。
/// 只有一个频道（或当前台不在列表里）时没有别的台可换，回 null。
int? steppedIptvChannelIndex({
  required int length,
  required int current,
  required int delta,
}) {
  if (length < 2 || current < 0 || current >= length) return null;
  final int next = (current + delta) % length;
  return next == current ? null : next;
}
