/// 视频库 → 「媒体身份 → 系列名」（[SrsSeriesIndex]，反馈 MCJLSBR5Wg / BUG-6332）。
///
/// 一部视频属于哪个系列只有视频库说了算，判据与视频库折叠、播放页剧集列表同一份
/// （[applyVideoFolderCollectionPolicy]）：主合集的名字；不在任何合集里时，刮削资料认出它是哪部剧的一集就用剧名。
/// 复习出处按它分组，不再依赖制卡那一刻写进卡里的系列名。
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:fushi_engine/media/video/video_folder_collection_policy.dart';
import 'package:fushi_engine/srs/srs_series_index.dart';

/// 库里每部视频的系列名（没有系列的不列），键是库 uid 与（算好了的）整文件 sha256。
///
/// 同一份内容在库里有几行时（同一个文件放了两处），sha256 那个键取 uid 最小的、有系列的那一行。
Map<String, String> buildVideoSeriesTitles({
  required List<VideoBookRow> books,
  required List<MediaCollectionRow> collections,
  required List<MediaCollectionItemRow> items,
  required List<MediaSourceRow> sources,
  required Map<String, String> showTitleByUid,
  required Map<String, String> fingerprintByUid,
}) {
  final Map<String, int> rawPrimary = <String, int>{};
  for (final MediaCollectionItemRow item in items) {
    final String key = '${item.mediaType}|${item.entryKey}';
    final int? known = rawPrimary[key];
    if (known == null || item.collectionId < known) {
      rawPrimary[key] = item.collectionId;
    }
  }
  final Map<String, int> primary = applyVideoFolderCollectionPolicy(
    primary: rawPrimary,
    collections: collections,
    items: items,
    books: books,
    sources: sources,
  );
  final Map<int, String> names = <int, String>{
    for (final MediaCollectionRow c in collections) c.id: c.name.trim(),
  };
  final List<String> uids = <String>[
    for (final VideoBookRow b in books) b.bookUid,
  ]..sort();
  final Map<String, String> out = <String, String>{};
  for (final String uid in uids) {
    final String? collection =
        names[primary[MediaKind.video.compositeKey(uid)]];
    final String title = collection != null && collection.isNotEmpty
        ? collection
        : (showTitleByUid[uid] ?? '').trim();
    if (title.isEmpty) continue;
    out[uid] = title;
    final String? hash = fullVideoContentHashOf(fingerprintByUid[uid]);
    if (hash != null) out.putIfAbsent(hash, () => title);
  }
  return out;
}

/// 推导用到的视频行字段（[applyVideoFolderCollectionPolicy] 与下面的推导）：身份、所属
/// 来源、分组方式、文件路径。播放断点不在内——边看边制卡时不该每条命令重建一遍索引。
bool _seriesInputsDiffer(VideoBookRow? before, VideoBookRow? after) =>
    before?.bookUid != after?.bookUid ||
    before?.sourceId != after?.sourceId ||
    before?.videoGroupingMode != after?.videoGroupingMode ||
    before?.videoPath != after?.videoPath;

/// [SrsSeriesIndexSource] 的视频库实现：读库与推导在一次性后台 isolate 里，相关的表没写过就给回上次那份。
class VideoSeriesIndexSource implements SrsSeriesIndexSource {
  VideoSeriesIndexSource(this._database);

  /// 此刻的库：app 会就地换一代（恢复备份、换数据目录），每次现取，换了就重新订阅、重新读。
  final FushiDatabase Function() _database;
  FushiDatabase? _watched;
  StreamSubscription<void>? _updates;

  /// 视频行以外的相关表每写一次 +1；视频行拿建索引时的那份书库行快照比
  /// （[_seriesInputsDiffer]）。
  int _writes = 0;
  ({int writes, VideoLibrarySnapshot books, Future<SrsSeriesIndex> index})?
  _held;

  @override
  Future<SrsSeriesIndex> current() async {
    final FushiDatabase db = _database();
    if (!identical(db, _watched)) {
      unawaited(_updates?.cancel());
      _watched = db;
      _held = null;
      _updates = db
          .tableUpdates(
            TableUpdateQuery.onAllTables(
              <ResultSetImplementation<dynamic, dynamic>>[
                db.mediaCollections,
                db.mediaCollectionItems,
                db.mediaSources,
                db.videoMetadataWorks,
                db.videoMetadataSeasons,
                db.videoMetadataEpisodes,
                db.videoContentFingerprints,
              ],
            ),
          )
          .listen((_) => _writes++);
    }
    final VideoLibrarySnapshot books = await VideoLibraryProjection.of(
      db,
    ).current();
    // 对齐视频行期间换了库：按新库重来。
    if (!identical(db, _watched)) return current();
    final ({
      int writes,
      VideoLibrarySnapshot books,
      Future<SrsSeriesIndex> index,
    })?
    held = _held;
    if (held != null &&
        held.writes == _writes &&
        !books.differsFrom(held.books, _seriesInputsDiffer)) {
      return held.index;
    }
    final Future<SrsSeriesIndex> index = _load(db);
    _held = (writes: _writes, books: books, index: index);
    // 没读成的不留着：下一条命令重读。
    index.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_held?.index, index)) _held = null;
      },
    );
    return index;
  }

  Future<SrsSeriesIndex> _load(FushiDatabase db) async =>
      _loadInBackground(await db.backgroundConnection());

  /// 放掉表变更订阅（随拥有它的 provider / 服务一起）。
  Future<void> dispose() async {
    await _updates?.cancel();
    _updates = null;
    _watched = null;
    _held = null;
  }
}

/// 闭包只捕获本函数的参数（可发送），不碰调用方的库对象。
Future<SrsSeriesIndex> _loadInBackground(FushiSharedConnection connection) =>
    runIsolateWithRoots<SrsSeriesIndex>(() async {
      final FushiDatabase db = await connection.open();
      try {
        return await loadVideoSeriesIndex(db);
      } finally {
        await db.close();
      }
    }, debugName: 'fushi-video-series-index');

/// 从库里读一份（[VideoSeriesIndexSource] 在后台 isolate 里调）。
Future<SrsSeriesIndex> loadVideoSeriesIndex(FushiDatabase db) async {
  final Map<String, String> titles = buildVideoSeriesTitles(
    books: await VideoLibraryProjection.of(db).rows(),
    collections: await db.getAllMediaCollections(),
    items: await db.getLibraryVideoMemberRows(),
    sources: await db.getMediaSourcesByKind('video'),
    showTitleByUid: await db.getVideoShowTitlesByBook(),
    fingerprintByUid: <String, String>{
      for (final VideoContentFingerprintRow row
          in (await db.allVideoContentFingerprints()).values)
        row.bookUid: row.fingerprint,
    },
  );
  final List<String> keys = titles.keys.toList()..sort();
  return SrsSeriesIndex(
    rev: sha256
        .convert(
          utf8.encode(
            jsonEncode(<Object?>[
              for (final String k in keys) <String>[k, titles[k]!],
            ]),
          ),
        )
        .toString(),
    titles: titles,
  );
}
