/// 撤销一次 IPTV 列表导入（操作 `video.iptv.import`）：
/// - 拿掉的旧频道连同标签、分栏指定、合集成员、移空的合集和封面一起放回
///   （[backUpIptvRemoval] 存的那一份）；
/// - 加进来的按 [importIptvChannels] 交回的凭据逐条核对，只收回这次新建且之后没人碰过的
///   频道行、这次加的合集成员与因此空掉的新建合集。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_compute/fushi_compute.dart' show ffcSha256File;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/cover_file_writer.dart'
    show isDecodableImageFile;
import 'package:fushi_engine/media/video/m3u8_playlist.dart'
    show kIptvChannelBookUidPrefix;
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOrigin;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/media_cover_service.dart';
import 'package:fushi/src/media/metadata/undo_backup_retention.dart';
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
    this.restored = 0,
    this.notRestored = 0,
    this.restoredAnything = false,
  });

  /// 有任何一条旧频道相关记录放了回去（频道行没删、只是移出的合集成员也算）。
  final bool restoredAnything;

  /// 放回的旧频道行数。
  final int restored;

  /// 之后又变过、没能放回的旧频道相关记录数（频道行、标签、合集……）。
  final int notRestored;

  /// 收回的条数：删掉的频道行 + 移出已有合集的已有频道。
  final int reverted;

  /// 用户之后用过 / 改过而保留的条数。
  final int kept;

  /// 已经不在的条数（之后被用户删掉 / 移走）。
  final int gone;
}

/// 备份保留时长（与其余撤销备份一致）。
const Duration kIptvRemovalBackupRetention = Duration(days: 30);

/// 旧频道的备份已不在（超过 [kIptvRemovalBackupRetention] 或被清掉 / 改动过），什么都没动。
class IptvRemovalBackupMissing implements Exception {
  const IptvRemovalBackupMissing();
}

/// 把一次导入拿掉的旧频道存进 [directory]：改掉的每一行（[log]）写成一个 JSON 文件，被删
/// 频道的封面各复制一份（行一删，封面文件就由受管文件账本回收）。返回凭据里 `removed` 的值。
///
/// 在导入的事务里调：备份没落盘就不提交删除。
Future<Map<String, Object?>> backUpIptvRemoval({
  required RowUndoLog log,
  required List<VideoBookRow> deleted,
  required Directory directory,
}) async {
  await directory.create(recursive: true);
  final DateTime now = DateTime.now();
  await pruneUndoBackups(
    directory,
    cutoff: now.subtract(kIptvRemovalBackupRetention),
    logTag: 'video.iptvBackup',
  );
  final CoverMetaStore store = CoverMetaStore(await VideoStorage.coversDir());
  final int stamp = now.microsecondsSinceEpoch;
  final List<Object?> covers = <Object?>[];
  for (final VideoBookRow row in deleted) {
    final String? path = rootRegistry.tryResolveNullable(row.coverPath);
    // 不是完整图片的（旧版本存下的坏文件）没有可放回的：写封面的唯一入口本来就不收它。
    if (path == null ||
        !await File(path).exists() ||
        !await isDecodableImageFile(File(path))) {
      continue;
    }
    final File copy = await copyFileToDisk(
      File(path),
      p.join(directory.path, '${stamp}_${covers.length}_${p.basename(path)}'),
    );
    covers.add(<String, Object?>{
      'uid': row.bookUid,
      'path': row.coverPath!.encode(),
      'backup': copy.path,
      'meta': (await store.getFresh(row.bookUid))?.toJson(),
    });
  }
  final File file = File(p.join(directory.path, '${stamp}_iptv.json'));
  await file.writeAsString(
    jsonEncode(<String, Object?>{'rows': log.toJson(), 'covers': covers}),
    flush: true,
  );
  return <String, Object?>{
    'channels': deleted.length,
    'backup': file.path,
    'backupSha': await ffcSha256File(file.path),
  };
}

/// [backUpIptvRemoval] 存下的那一份。
class _RemovalBackup {
  _RemovalBackup(this.log, this.covers);

  /// 凭据里没有 `removed` 时为 null；备份不在 / 对不上抛 [IptvRemovalBackupMissing]。
  static Future<_RemovalBackup?> read(Object? removed) async {
    if (removed == null) return null;
    if (removed is! Map ||
        removed['backup'] is! String ||
        removed['backupSha'] is! String) {
      throw const FormatException('iptv import receipt: removed');
    }
    final File file = File(removed['backup'] as String);
    if (!await file.exists() ||
        await ffcSha256File(file.path) != removed['backupSha']) {
      throw const IptvRemovalBackupMissing();
    }
    final Map<String, Object?> json =
        (jsonDecode(await file.readAsString()) as Map<Object?, Object?>)
            .cast<String, Object?>();
    return _RemovalBackup(
      RowUndoLog.fromJson(json['rows']! as List<Object?>),
      <Map<String, Object?>>[
        for (final Object? c in json['covers']! as List<Object?>)
          (c! as Map<Object?, Object?>).cast<String, Object?>(),
      ],
    );
  }

  final RowUndoLog log;
  final List<Map<String, Object?>> covers;

  /// 被删的频道 uid。
  late final Set<String> uids = _videoUids(log.entries);
}

Set<String> _videoUids(Iterable<RowUndoEntry> entries) => <String>{
  for (final RowUndoEntry e in entries)
    if (e.table == 'video_books' && e.op == RowUndoOp.delete)
      e.before!['book_uid']! as String,
};

/// 按 [receipt] 收回一次导入；凭据形状不对抛 [FormatException]，封面资料正在清理、
/// 此刻不能动时返回 null；旧频道的备份不在抛 [IptvRemovalBackupMissing]。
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
  final _RemovalBackup? removal = await _RemovalBackup.read(receipt['removed']);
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
    <String>{...digests.keys, ...?removal?.uids},
    () async {
      final Directory coversDir = await VideoStorage.coversDir();
      final CoverMetaStore store = CoverMetaStore(coversDir);
      for (final String uid in digests.keys) {
        if (await store.getFresh(uid) case final CoverMeta meta) {
          covers[uid] = meta;
        }
      }
      result = await db.writeLockedTransaction(
        () =>
            _revertInTransaction(db, repo, digests, imported, covers, removal),
      );
      if (removal != null) await _restoreCovers(db, store, removal);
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
  _RemovalBackup? removal,
) async {
  // 先放回后来拿掉的，再收回先加进来的：倒着走，合集次序才对得上凭据。
  final RowUndoResult? restored = removal == null
      ? null
      : await db.applyRowUndo(removal.log);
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
  return IptvImportRevert(
    reverted: reverted,
    kept: kept,
    gone: gone,
    restoredAnything: restored?.applied.isNotEmpty ?? false,
    restored: _videoUids(restored?.applied ?? const <RowUndoEntry>[]).length,
    // 移出墓碑只是同步记账：成员已被重新加入时它本来就该没了，不算没放回。
    notRestored: (restored?.skipped ?? const <RowUndoEntry>[])
        .where(
          (RowUndoEntry e) =>
              e.table != db.collectionMemberTombstones.actualTableName,
        )
        .length,
  );
}

/// 放回被删频道的封面：行此刻仍指着原路径、那里没有文件时才写。行先放回再写文件——路径重新
/// 被引用之后，回收器才不会把它当孤儿删掉。
Future<void> _restoreCovers(
  FushiDatabase db,
  CoverMetaStore store,
  _RemovalBackup removal,
) async {
  final Map<String, VideoBookRow> rows = <String, VideoBookRow>{
    for (final VideoBookRow r in await db.getVideoBooksByBookUids(removal.uids))
      r.bookUid: r,
  };
  for (final Map<String, Object?> cover in removal.covers) {
    final String uid = cover['uid']! as String;
    final StoredPath? current = rows[uid]?.coverPath;
    final String? path = rootRegistry.tryResolveNullable(current);
    final File backup = File(cover['backup']! as String);
    if (current?.encode() != cover['path'] ||
        path == null ||
        await File(path).exists() ||
        !await backup.exists()) {
      continue;
    }
    await MediaCoverService.applyCoverFile(source: backup, destPath: path);
    if (cover['meta'] case final Map<Object?, Object?> meta) {
      await store.set(uid, CoverMeta.fromJson(meta.cast<String, Object?>()));
    }
  }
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
