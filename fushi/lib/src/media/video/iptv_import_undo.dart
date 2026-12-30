/// 撤销一次「只加不减」的 IPTV 列表导入（[IptvMissingChannels.keep]，操作
/// `video.iptv.import`）：按 [importIptvChannels] 交回的凭据逐条核对，只收回这次新建且
/// 之后没人碰过的频道行、这次加的合集成员与因此空掉的新建合集。
library;

import 'dart:io' show Directory;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart'
    show kIptvChannelBookUidPrefix;
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOrigin;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_storage.dart';

import 'package:fushi/src/media/video/iptv_playlist_import.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show StreamVideoUrlImporter;
import 'package:fushi/src/media/video/video_user_traces.dart';

/// [revertIptvImport] 的结果。
class IptvImportRevert {
  const IptvImportRevert({
    required this.reverted,
    required this.kept,
    required this.gone,
  });

  /// 收回的条数：删掉的频道行 + 移出已有合集的已有频道。
  final int reverted;

  /// 用户之后用过 / 改过而保留的条数。
  final int kept;

  /// 已经不在的条数（之后被用户删掉 / 移走）。
  final int gone;
}

/// 按 [receipt] 收回一次导入；凭据形状不对抛 [FormatException]，封面资料正在清理、
/// 此刻不能动时返回 null。
///
/// 频道行保留的条件（任一）：行内容变了、换过封面、有用户痕迹
/// （[videoBookUidsWithUserTraces]）、被放进别的合集，或所在的新建合集被用户改过
/// （改名 / 封面 / 标签 / 资料 / 关联 / 另加了成员）。已有合集只移出这次加进去的成员，
/// 移完会变空就不移（合集不能因为撤销而消失）；成员次序此刻仍是导入写下的才放回原序。
Future<IptvImportRevert?> revertIptvImport({
  required FushiDatabase db,
  required VideoBookRepository repo,
  required Map<String, Object?> receipt,
}) async {
  final Object? prefix = receipt['prefix'];
  final Object? channels = receipt['channels'];
  final Object? collections = receipt['collections'];
  if (prefix is! String ||
      !prefix.startsWith(kIptvChannelBookUidPrefix) ||
      channels is! Map ||
      collections is! List) {
    throw const FormatException('iptv import receipt');
  }
  // 台标还在后台下就停掉：否则行删了封面还会接着写。
  cancelIptvLogoJob(prefix);
  final Map<String, String> digests = <String, String>{
    for (final MapEntry<Object?, Object?> e in channels.entries)
      '$prefix${e.key}': '${e.value}',
  };
  final List<_ImportedCollection> imported = <_ImportedCollection>[
    for (final Object? c in collections)
      _ImportedCollection.fromJson((c! as Map).cast<String, Object?>(), prefix),
  ];
  final Map<String, CoverMeta> covers = <String, CoverMeta>{};
  IptvImportRevert? result;
  await StreamVideoUrlImporter.withVideoCreationLock(
    db,
    digests.keys,
    () async {
      final Directory coversDir = await VideoStorage.coversDir();
      final CoverMetaStore store = CoverMetaStore(coversDir);
      for (final String uid in digests.keys) {
        if (await store.getFresh(uid) case final CoverMeta meta) {
          covers[uid] = meta;
        }
      }
      result = await db.writeLockedTransaction(
        () => _revertInTransaction(db, repo, digests, imported, covers),
      );
      return true;
    },
  );
  return result;
}

/// 凭据里的一个合集。
class _ImportedCollection {
  _ImportedCollection.fromJson(Map<String, Object?> json, String prefix)
    : id = json['id']! as int,
      digest = json['digest'] as String?,
      added = _uids(json['added'], prefix)!,
      orderBefore = _uids(json['orderBefore'], prefix),
      orderAfter = _uids(json['orderAfter'], prefix);

  static List<String>? _uids(Object? raw, String prefix) => raw is List
      ? <String>[for (final Object? suffix in raw) '$prefix$suffix']
      : null;

  final int id;

  /// 只有本次新建的合集有。
  final String? digest;
  final List<String> added;
  final List<String>? orderBefore;
  final List<String>? orderAfter;
}

CollectionMemberKey _member(String uid) =>
    (mediaType: MediaKind.video.dbValue, entryKey: uid);

Future<IptvImportRevert> _revertInTransaction(
  FushiDatabase db,
  VideoBookRepository repo,
  Map<String, String> digests,
  List<_ImportedCollection> imported,
  Map<String, CoverMeta> covers,
) async {
  final Map<String, VideoBookRow> rows = <String, VideoBookRow>{
    for (final VideoBookRow r in await db.getVideoBooksByBookUids(
      digests.keys.toSet(),
    ))
      r.bookUid: r,
  };
  final Set<String> keep = await videoBookUidsWithUserTraces(db, rows.keys);
  for (final VideoBookRow row in rows.values) {
    final CoverOrigin? cover = covers[row.bookUid]?.origin;
    if (iptvChannelRowDigest(row) != digests[row.bookUid] ||
        (row.coverPath != null &&
            cover != null &&
            cover != CoverOrigin.autoFrame)) {
      keep.add(row.bookUid);
    }
  }

  // 合集此刻的成员；这次没写过的合集里出现新建频道 = 用户自己放进去的。
  final Set<int> ours = <int>{
    for (final _ImportedCollection c in imported) c.id,
  };
  final Map<int, List<MediaCollectionItemRow>> members =
      <int, List<MediaCollectionItemRow>>{};
  for (final MediaCollectionItemRow item in await db.getAllCollectionItems()) {
    if (ours.contains(item.collectionId)) {
      (members[item.collectionId] ??= <MediaCollectionItemRow>[]).add(item);
    } else if (item.mediaType == MediaKind.video.dbValue &&
        rows.containsKey(item.entryKey)) {
      keep.add(item.entryKey);
    }
  }
  bool added(_ImportedCollection c, MediaCollectionItemRow i) =>
      i.mediaType == MediaKind.video.dbValue && c.added.contains(i.entryKey);
  final Set<int> keptCollections = <int>{};
  for (final _ImportedCollection c in imported) {
    final List<MediaCollectionItemRow>? now = members[c.id];
    if (now == null) continue;
    final Set<String> mine = c.added.toSet();
    final bool onlyMine = now.every(
      (MediaCollectionItemRow i) =>
          i.mediaType == MediaKind.video.dbValue && mine.contains(i.entryKey),
    );
    final bool touched = c.digest == null
        ? onlyMine
        : !onlyMine || await _collectionTouched(db, c.id, c.digest!);
    if (!touched) continue;
    keptCollections.add(c.id);
    keep.addAll(mine.where(rows.containsKey));
  }

  int reverted = 0;
  int kept = keep.length;
  int gone = digests.length - rows.length;
  final Map<int, List<CollectionMemberKey>> reorder =
      <int, List<CollectionMemberKey>>{};
  for (final _ImportedCollection c in imported) {
    if (c.digest != null) continue; // 新建合集随频道行删空而自删。
    final Set<String> now = <String>{
      for (final MediaCollectionItemRow i
          in members[c.id] ?? const <MediaCollectionItemRow>[])
        if (added(c, i)) i.entryKey,
    };
    // 本来就在库里、这次重新加进合集的频道：只移出合集，行不动。
    final List<String> rejoined = <String>[
      for (final String uid in c.added)
        if (!digests.containsKey(uid)) uid,
    ];
    final List<String> leaving = keptCollections.contains(c.id)
        ? const <String>[]
        : rejoined.where(now.contains).toList(growable: false);
    final List<String> ownNow = <String>[
      for (final MediaCollectionItemRow i in await db.getCollectionItems(c.id))
        if (i.mediaType == MediaKind.video.dbValue &&
            (c.orderAfter?.contains(i.entryKey) ?? false))
          i.entryKey,
    ];
    final List<String> before = c.orderBefore ?? const <String>[];
    if (before.isNotEmpty &&
        _sameOrder(ownNow, c.orderAfter ?? const <String>[])) {
      reorder[c.id] = <CollectionMemberKey>[
        for (final String u in before) _member(u),
      ];
    }
    await db.removeAllFromCollection(
      c.id,
      leaving.map(_member),
      userIntent: false,
    );
    reverted += leaving.length;
    gone += rejoined.where((String u) => !now.contains(u)).length;
    if (keptCollections.contains(c.id)) {
      kept += rejoined.where(now.contains).length;
    }
  }
  final List<String> removing = <String>[
    for (final String uid in rows.keys)
      if (!keep.contains(uid)) uid,
  ];
  await repo.deleteVideoBooks(removing);
  reverted += removing.length;
  await db.reorderCollectionsAutomatically(reorder);
  return IptvImportRevert(reverted: reverted, kept: kept, gone: gone);
}

bool _sameOrder(List<String> a, List<String> b) =>
    a.length == b.length &&
    <int>[for (int i = 0; i < a.length; i++) i].every((int i) => a[i] == b[i]);

/// 本次新建的合集之后被用户改过（改名 / 封面 / 顺序 / 标签 / 资料 / 关联）。
Future<bool> _collectionTouched(FushiDatabase db, int id, String digest) async {
  final MediaCollectionRow? row = await db.getMediaCollectionById(id);
  if (row == null || iptvCollectionDigest(row) != digest) return true;
  final String key = collectionTagEntryKey(id);
  final String kind = MediaLinkKind.videoCollection.dbValue;
  return (await db.getTagsForCollection(id)).isNotEmpty ||
      await db.getCollectionScrapeMeta(id) != null ||
      (await (db.select(db.collectionRelations)
                ..where((t) => t.collectionId.equals(id))
                ..limit(1))
              .get())
          .isNotEmpty ||
      (await (db.select(db.mediaLinks)
                ..where(
                  (t) =>
                      (t.fromKind.equals(kind) & t.fromKey.equals(key)) |
                      (t.toKind.equals(kind) & t.toKey.equals(key)),
                )
                ..limit(1))
              .get())
          .isNotEmpty;
}
