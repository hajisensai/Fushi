import 'dart:io';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:fushi_audio/fushi_audio.dart' show audiobookTitleForAudioPaths;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;
import 'package:fushi_engine/media/cover_file_writer.dart'
    show CoverImageInvalidException;
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart';
import 'package:fushi_engine/media/metadata/image_download.dart'
    show ImageDownloadException;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/metadata/book_metadata_scrape_facade.dart'
    show itemScrapeDetailsFromJson, itemScrapeDetailsToJson;
import 'package:fushi/src/media/metadata/undo_backup_retention.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show fushiBooksProvider, srtBooksProvider;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 单本书 / 漫画 / 字幕书 / 游戏的刮削资料与横版背景（v161 `item_scrape_meta` /
/// `item_images`）的控制通道路由：`fushi_cli library scrape-meta get|set|clear`。
///
/// 写入经 [ItemScrapeStore]（与书籍刮削写回、游戏元数据刮削同一个入口），图片走
/// 同一个原子落盘 writer。这里的图是明确的用户 / AI 写入：走用户口径、上来源锁
/// （v183），之后的刮削不覆盖。主要用途是脚本造测试数据 / 手动补资料；书架、游戏库的
/// 系列色块订阅表变化，写完即刷新。条目键与 `library ls` 同形（`book:` / `srt:` /
/// `game:`；视频有自己的刮削宿主，回 422）。
List<CtlRoute> buildLibraryScrapeCtlRoutes(OpContext context) {
  AppModel app() => context.appModel;
  final OpGates gates = context.gates;

  return <CtlRoute>[
    CtlRoute.get('$kLibraryScrapeCtlItems/:key/scrape-meta', (
      CtlCall call,
    ) async {
      final ItemScrapeKey key = await resolveLibraryItemScrapeKey(
        app(),
        call.params['key'] ?? '',
      );
      return itemScrapeStateJson(app().database, call.params['key']!, key);
    }),
    CtlRoute.put('$kLibraryScrapeCtlItems/:key/scrape-meta', (
      CtlCall call,
    ) async {
      final String raw = call.params['key'] ?? '';
      final ItemScrapeKey key = await resolveLibraryItemScrapeKey(app(), raw);
      final ItemScrapeStore store = libraryItemScrapeStoreFactory(
        app().database,
      );
      final ItemScrapeDetails patch = _detailsOf(call);
      // 写完立即在同一事务里留下元数据回执。两次图片下载期间发生的
      // 独立编辑不能被当成本次操作的写入，网络和图片文件不进入这个事务。
      final FushiDatabase db = app().database;
      final Map<String, Object?>? written = await db.transaction(() async {
        if (call.optBool('replace') == true) {
          await store.writeMeta(key, patch, overrideLocked: true);
        } else {
          await store.mergeMeta(key, patch);
        }
        final ItemScrapeMetaRow? row = await db.getItemScrapeMeta(
          key.mediaType,
          key.entryKey,
        );
        return row == null
            ? null
            : itemScrapeDetailsToJson(ItemScrapeDetails.fromRow(row));
      });
      await _setImage(
        store,
        key,
        MediaImageKind.backdrop,
        path: call.optString('backdropPath'),
        url: call.optString('backdropUrl'),
      );
      await _setImage(
        store,
        key,
        MediaImageKind.logo,
        path: call.optString('logoPath'),
        url: call.optString('logoUrl'),
      );
      _refresh(context);
      return <String, Object?>{
        ...await itemScrapeStateJson(db, raw, key),
        'meta': written,
      };
    }, availabilityFor: gates.writes),
    CtlRoute.delete('$kLibraryScrapeCtlItems/:key/scrape-meta', (
      CtlCall call,
    ) async {
      final String raw = call.params['key'] ?? '';
      final ItemScrapeKey key = await resolveLibraryItemScrapeKey(app(), raw);
      // 附加图文件随行删除进受管文件账本的回收（回收器在后台删），这里只删行。`files`
      // 是这次删除交给回收器的文件数（同一事务里待删行数的差）：字段保留原名与「删掉的
      // 图片文件数」语义（ctl / CLI 只增不改），新增 `filesReclaimedAsync` 说明是后台删。
      final FushiDatabase db = app().database;
      final int released = await db.transaction(() async {
        final int before = await managedFilesPendingDeleteCount(db);
        await db.deleteItemScrapeDataFor(key.mediaType, <String>[key.entryKey]);
        return await managedFilesPendingDeleteCount(db) - before;
      });
      _refresh(context);
      return <String, Object?>{
        'key': raw,
        'cleared': true,
        'files': released,
        'filesReclaimedAsync': true,
      };
    }, availabilityFor: gates.writes),
  ];
}

/// 测试接缝：路由用它造写入口（测试注入临时图片目录 / 下载桩）。
@visibleForTesting
ItemScrapeStore Function(FushiDatabase db) libraryItemScrapeStoreFactory =
    ItemScrapeStore.new;

/// 路由前缀（与 `library` 其它条目路由同一根，路由表测试要求 library 路由都在它下面）。
const String kLibraryScrapeCtlItems = '/api/admin/library/items';

void _refresh(OpContext context) {
  context.ref
    ..invalidate(fushiBooksProvider(JapaneseLanguage.instance))
    ..invalidate(srtBooksProvider);
}

/// `book:<bookKey>` / `srt:<uid>` / `game:<id>` → 条目刮削身份（同合集成员口径：
/// 书 = EpubBooks.uid）。条目不存在 404，视频 422。
///
/// [lookup] 缺省判锁；撤销还原给 [CtlLibraryLookup.ignoringLock]。
Future<ItemScrapeKey> resolveLibraryItemScrapeKey(
  AppModel app,
  String raw, {
  CtlLibraryLookup? lookup,
}) async {
  final LibraryCtlKey? key = LibraryCtlKey.tryParse(raw);
  if (key == null) {
    throw CtlFailure.badRequest('条目键「$raw」格式不对（见 library ls）');
  }
  if (key.store == LibraryCtlStore.video) {
    throw const CtlFailure.rejected(
      '视频的刮削资料走视频刮削（video scrape …），这里只管书 / 漫画 / 有声书 / 游戏',
    );
  }
  final FushiDatabase db = app.database;
  await (lookup ?? CtlLibraryLookup(db)).rejectHidden(key);
  switch (key.store) {
    case LibraryCtlStore.book:
      final String? uid = await db.resolveEpubBookUid(key.id);
      if (uid == null || uid.isEmpty) {
        throw CtlFailure.notFound('书架里没有 ${key.wire}');
      }
      return ItemScrapeKey(MediaKind.epub, uid);
    case LibraryCtlStore.srt:
      if (await db.getSrtBookByUid(key.id) == null) {
        throw CtlFailure.notFound('书架里没有 ${key.wire}');
      }
      return ItemScrapeKey(MediaKind.srt, key.id);
    case LibraryCtlStore.game:
      if (await db.getGalgame(key.id) == null) {
        throw CtlFailure.notFound('游戏库里没有 ${key.wire}');
      }
      return ItemScrapeKey(MediaKind.game, key.id);
    case LibraryCtlStore.video:
      throw StateError('unreachable');
  }
}

/// 条目当前的刮削资料 + 附加图（线上形状，CLI / AI / 撤销快照共用）。
Future<Map<String, Object?>> itemScrapeStateJson(
  FushiDatabase db,
  String raw,
  ItemScrapeKey key,
) async {
  final ItemScrapeMetaRow? meta = await db.getItemScrapeMeta(
    key.mediaType,
    key.entryKey,
  );
  return <String, Object?>{
    'key': raw,
    'mediaType': key.mediaType.dbValue,
    'entryKey': key.entryKey,
    'meta': meta == null
        ? null
        : itemScrapeDetailsToJson(ItemScrapeDetails.fromRow(meta)),
    'images': <Map<String, Object?>>[
      for (final ItemImageRow row in await db.getItemImages(
        key.mediaType,
        key.entryKey,
      ))
        <String, Object?>{
          'kind': row.kind,
          'position': row.position,
          'path': rootRegistry.localPathOrEmpty(row.path),
          if (row.sourceUrl != null) 'sourceUrl': row.sourceUrl,
          'userChosen': row.userChosen,
          'modifiedUs': _imageRevision(row),
        },
    ],
  };
}

/// `set` 的撤销快照：[itemScrapeStateJson] + 这次要写的每种图执行前那张的备份
/// （`imageBackups`：kind → [ItemImageBackup] JSON；执行前没有 = 不出现）。图文件按
/// 条目定名、写新图会覆盖旧文件，不先备份就无从撤销。
Future<Map<String, Object?>> captureItemScrapeUndo(
  AppModel app,
  CtlCall call,
) async {
  final String raw = call.params['key'] ?? '';
  final ItemScrapeKey key = await resolveLibraryItemScrapeKey(app, raw);
  final Map<String, Object?> state = await itemScrapeStateJson(
    app.database,
    raw,
    key,
  );
  final ItemScrapeStore store = libraryItemScrapeStoreFactory(app.database);
  final Directory backupDir = itemScrapeUndoBackupDirectory(app);
  final Map<String, Object?> backups = <String, Object?>{};
  for (final (MediaImageKind kind, String pathParam, String urlParam)
      in _imageParams) {
    if (call.optString(pathParam) == null && call.optString(urlParam) == null) {
      continue;
    }
    final ItemImageBackup? backup = await store.backupImage(
      key,
      kind,
      backupDir,
    );
    if (backup != null) backups[kind.dbValue] = backup.toJson();
  }
  await pruneUndoBackups(
    backupDir,
    cutoff: DateTime.now().subtract(const Duration(days: 30)),
    logTag: 'library.scrape-meta.undo',
  );
  return <String, Object?>{...state, 'imageBackups': backups};
}

/// 条目附加图撤销备份目录（`<thumbnails>/undo_backups/item_images/`，与书封面 /
/// 游戏刮削撤销备份同一落点，30 天清理）。
Directory itemScrapeUndoBackupDirectory(AppModel app) => Directory(
  p.join(app.thumbnailsDirectory.path, 'undo_backups', 'item_images'),
);

/// `set` 能写的图：种类 + 本地路径参数 + URL 参数。
const List<(MediaImageKind, String, String)> _imageParams =
    <(MediaImageKind, String, String)>[
      (MediaImageKind.backdrop, 'backdropPath', 'backdropUrl'),
      (MediaImageKind.logo, 'logoPath', 'logoUrl'),
    ];

int? _imageRevision(ItemImageRow row) {
  final String? path = rootRegistry.tryResolve(row.path);
  if (path == null) return null;
  final FileStat stat = File(path).statSync();
  return stat.type == FileSystemEntityType.file
      ? stat.modified.microsecondsSinceEpoch
      : null;
}

const Set<String> itemScrapeOwnedFields = <String>{
  'source',
  'subjectId',
  'title',
  'originalTitle',
  'summary',
  'airDate',
  'rating',
  'ratingCount',
  'tags',
  'detailUrl',
  'backdrop',
  'logo',
};

/// 与 ItemScrapeDetails.overlay 一致，未提供的字段和空标签列表不会覆盖旧值。
List<String> itemScrapeChanges(CtlCall call) {
  final Map<String, Object?> patch = itemScrapeDetailsToJson(_detailsOf(call));
  final bool replace = call.optBool('replace') == true;
  return <String>[
    for (final MapEntry<String, Object?> entry in patch.entries)
      if (itemScrapeOwnedFields.contains(entry.key) &&
          (replace ||
              (entry.value != null &&
                  (entry.key != 'tags' || (entry.value! as List).isNotEmpty))))
        entry.key,
    for (final (MediaImageKind kind, String path, String url) in _imageParams)
      if (call.optString(path) != null || call.optString(url) != null)
        kind.dbValue,
  ];
}

Map<String, Object?> _metaMap(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : <String, Object?>{};

/// 只还原本次写入且仍匹配的元数据字段。图的写锁由引擎的 slot 持有，
/// 每张图独立执行条件恢复，不将文件复制与元数据回滚混成一个事务。
Future<OpUndoOutcome> restoreItemScrapeState(
  AppModel app,
  String raw,
  Map<String, Object?> before, {
  required Map<String, Object?> expected,
  required Set<String> fields,
}) async {
  final ItemScrapeKey key = await resolveLibraryItemScrapeKey(
    app,
    raw,
    lookup: CtlLibraryLookup.ignoringLock(app.database),
  );
  if (before['entryKey'] != key.entryKey ||
      expected['entryKey'] != key.entryKey ||
      expected['mediaType'] != key.mediaType.dbValue ||
      before['mediaType'] != expected['mediaType']) {
    return const OpUndoOutcome.superseded();
  }
  final FushiDatabase db = app.database;
  final ItemScrapeStore store = libraryItemScrapeStoreFactory(db);
  final List<String> conflicts = <String>[];
  int restored = 0;
  final Map<String, Object?> previous = _metaMap(before['meta']);
  final Map<String, Object?> written = _metaMap(expected['meta']);
  bool same(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);
  await db.transaction(() async {
    final ItemScrapeMetaRow? row = await db.getItemScrapeMeta(
      key.mediaType,
      key.entryKey,
    );
    final Map<String, Object?> current = row == null
        ? <String, Object?>{}
        : itemScrapeDetailsToJson(ItemScrapeDetails.fromRow(row));
    final Map<String, Object?> merged = Map<String, Object?>.of(current);
    final List<Object?> locks =
        current['lockedFields'] as List<Object?>? ?? const <Object?>[];
    final List<Object?> oldLocks =
        written['lockedFields'] as List<Object?>? ?? const <Object?>[];
    for (final String field in fields.intersection(written.keys.toSet())) {
      if (same(previous[field], written[field])) continue;
      if (!same(current[field], written[field]) ||
          locks.contains(field) != oldLocks.contains(field)) {
        conflicts.add(field);
        continue;
      }
      merged[field] = previous[field];
      restored++;
    }
    if (restored == 0) return;
    final bool hasUnownedValue = current.entries.any(
      (MapEntry<String, Object?> entry) =>
          !fields.contains(entry.key) &&
          entry.value != null &&
          (entry.value is! List || (entry.value! as List).isNotEmpty),
    );
    if (before['meta'] == null && same(current, written) && !hasUnownedValue) {
      await db.deleteItemScrapeMeta(key.mediaType, key.entryKey);
    } else {
      await store.restoreMeta(key, itemScrapeDetailsFromJson(merged));
    }
  });

  Map<String, Object?>? image(Map<String, Object?> state, String kind) {
    for (final Object? row
        in state['images'] as List<Object?>? ?? const <Object?>[]) {
      if (row is Map && row['kind'] == kind && row['position'] == 0) {
        return _metaMap(row);
      }
    }
    return null;
  }

  for (final (MediaImageKind kind, _, _) in _imageParams) {
    final String field = kind.dbValue;
    if (!fields.contains(field)) continue;
    final Map<String, Object?>? after = image(expected, field);
    if (after == null) continue;
    final Object? rawBackup = _metaMap(before['imageBackups'])[field];
    final ItemImageBackup? backup = rawBackup is Map
        ? ItemImageBackup.fromJson(_metaMap(rawBackup))
        : null;
    if ((backup == null && image(before, field) != null) ||
        (backup != null &&
            (!p.isWithin(
                  itemScrapeUndoBackupDirectory(app).path,
                  backup.path,
                ) ||
                !File(backup.path).existsSync()))) {
      conflicts.add(field);
      continue;
    }
    final bool changed = await store.restoreImageIfCurrent(
      key,
      kind,
      backup,
      when: (ItemImageRow? row) =>
          row != null &&
          row.userChosen == after['userChosen'] &&
          row.sourceUrl == after['sourceUrl'] &&
          rootRegistry.localPathOrEmpty(row.path) == after['path'] &&
          after['modifiedUs'] != null &&
          after['modifiedUs'] == _imageRevision(row),
    );
    if (changed) {
      restored++;
    } else {
      conflicts.add(field);
    }
  }
  if (conflicts.isEmpty) return const OpUndoOutcome.done();
  return restored == 0
      ? const OpUndoOutcome.superseded()
      : OpUndoOutcome.partial('保留后续修改的字段 ${conflicts.join(', ')}');
}

ItemScrapeDetails _detailsOf(CtlCall call) {
  final double? rating = _optDouble(call, 'rating');
  if (rating != null && (rating < 0 || rating > 10)) {
    throw CtlFailure.badRequest('rating 要在 0~10 之间：$rating');
  }
  final String? date = call.optString('date');
  final int? year = call.optInt('year');
  if (date != null && !RegExp(r'^\d{4}(-\d{2}(-\d{2})?)?$').hasMatch(date)) {
    throw CtlFailure.badRequest('date 要写成 YYYY / YYYY-MM / YYYY-MM-DD：$date');
  }
  return ItemScrapeDetails(
    source: call.optString('source') ?? ItemScrapeStore.manualSource,
    subjectId: call.optString('subjectId'),
    title: call.optString('title'),
    originalTitle: call.optString('originalTitle'),
    summary: call.optString('summary'),
    airDate: date ?? year?.toString(),
    rating: rating,
    ratingCount: call.optInt('ratingCount'),
    tags: call.stringList('genres'),
    detailUrl: call.optString('detailUrl'),
  );
}

double? _optDouble(CtlCall call, String name) {
  final Object? raw = call.body[name] ?? call.query[name];
  if (raw == null) return null;
  if (raw is num) return raw.toDouble();
  final double? parsed = double.tryParse('$raw'.trim());
  if (parsed == null) throw CtlFailure.badRequest('$name 必须是数字');
  return parsed;
}

Future<void> _setImage(
  ItemScrapeStore store,
  ItemScrapeKey key,
  MediaImageKind kind, {
  required String? path,
  required String? url,
}) async {
  if (path != null && url != null) {
    throw CtlFailure.badRequest('${kind.dbValue} 的本地路径与 URL 二选一');
  }
  try {
    if (path != null) {
      final File file = File(path);
      if (!file.isAbsolute) throw CtlFailure.badRequest('路径必须是绝对路径：$path');
      if (!file.existsSync()) throw CtlFailure.notFound('图片不存在：$path');
      await store.setUserImageFromFile(key, kind, file);
    } else if (url != null) {
      final Uri? uri = Uri.tryParse(url);
      if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
        throw CtlFailure.badRequest('url 只支持 http / https：$url');
      }
      await store.setUserImageFromUrl(key, kind, url);
    }
  } on CoverImageInvalidException {
    throw CtlFailure.rejected('${kind.dbValue} 图片无法解码，没有写入');
  } on ImageDownloadException catch (e) {
    throw CtlFailure.conflict('${kind.dbValue} 图片下载失败：$e');
  }
}
