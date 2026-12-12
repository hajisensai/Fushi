import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';

import 'package:fushi/src/media/source_library/source_folder_access.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show StreamVideoUrlImporter;
import 'package:fushi/src/mining/galgame_cover_lock.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_library_manage_routes.dart';
import 'package:fushi/src/ops/op_database_restore.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';

typedef _Data = Map<String, Object?>;

String _fingerprint(Object row) => sha256
    .convert(
      utf8.encode(
        jsonEncode(
          row,
          toEncodable: (Object? value) => switch (value) {
            StoredPathElement p => p.jsonValue,
            GalgameCoverOrigin origin => origin.wire,
            _ => throw ArgumentError('导入行包含无法核验的字段'),
          },
        ),
      ),
    )
    .toString();

List<_Data> _items(Object? rows) => <_Data>[
  if (rows is List)
    for (final Object? row in rows)
      if (row is Map) Map<String, Object?>.from(row),
];

/// 记录 DAO 实际插入的稳定身份。控制通道的 imported 状态也可能是按路径复用旧视频，
/// 不能凭返回的 key 或对比两次整库列表推断所有权。只保存摘要，不把路径或配置写入账本。
final class _Inserts {
  _Inserts(this.db);
  final FushiDatabase db;
  final Map<String, _Data> entries = <String, _Data>{};
  final Map<int, MediaSourceRow> sources = <int, MediaSourceRow>{};

  Future<void> inserted(Object row) async {
    switch (row) {
      case EpubBookRow():
        entries['book:${row.bookKey}'] = <String, Object?>{
          'key': 'book:${row.bookKey}',
          'uid': row.uid,
          'importedAt': row.importedAt,
          'sourceId': row.sourceId,
          'digest': _fingerprint(row.toJson()),
        };
      case VideoBookRow():
        entries['video:${row.bookUid}'] = <String, Object?>{
          'key': 'video:${row.bookUid}',
          'sourceId': row.sourceId,
          ...await StreamVideoUrlImporter.videoCreationReceipt(db, row),
        };
      case SrtBookRow():
        entries['srt:${row.uid}'] = <String, Object?>{
          'key': 'srt:${row.uid}',
          'digest': _fingerprint(row.toJson()),
        };
      case GalgameRow():
        entries['game:${row.id}'] = <String, Object?>{
          'key': 'game:${row.id}',
          'digest': _fingerprint(row.toJson()),
        };
      case MediaSourceRow():
        sources[row.id] = row;
    }
  }

  Future<_Data> receipt(Object? raw, {required bool sourceOnly}) async {
    final Map<Object?, Object?> result = raw is Map
        ? raw
        : const <Object?, Object?>{};
    final List<_Data> results = _items(result['results']);
    final Set<int> ids = <int>{
      if (sourceOnly && result['added'] == true && result['id'] is int)
        result['id']! as int,
      for (final _Data row in results)
        if (row['status'] == 'source_added' && row['sourceId'] is int)
          row['sourceId']! as int,
    };
    final Set<String> keys = <String>{
      for (final _Data row in results)
        if (row['status'] == 'imported') ...opUndoStrings(row['keys']),
    };
    final List<_Data> created = <_Data>[];
    for (final int id in ids) {
      final MediaSourceRow? inserted = sources[id];
      final MediaSourceRow? current = await db.getMediaSourceById(id);
      if (inserted == null ||
          current == null ||
          current.transport != 'local' ||
          current.createdAt != inserted.createdAt ||
          current.label != inserted.label ||
          current.mediaKind != inserted.mediaKind ||
          current.rootPath != inserted.rootPath ||
          current.configJson != inserted.configJson ||
          current.autoScan != inserted.autoScan ||
          current.recursive != inserted.recursive ||
          current.videoGroupingMode != inserted.videoGroupingMode ||
          current.isPrivate != inserted.isPrivate ||
          current.sortOrder != inserted.sortOrder ||
          current.autoOwnerSourceId != inserted.autoOwnerSourceId ||
          current.lastScanId > inserted.lastScanId + 1) {
        return const <String, Object?>{'unverified': true};
      }
      created.add(<String, Object?>{
        'id': id,
        'digest': _fingerprint(current.toJson()),
      });
    }
    return <String, Object?>{
      'entries': <Object?>[
        for (final MapEntry<String, _Data> e in entries.entries)
          if (keys.contains(e.key) || ids.contains(e.value['sourceId']))
            e.value,
      ],
      'sources': created,
      'jobs': _items(result['createdJobs']),
      'unverified':
          keys.any((String key) => !entries.containsKey(key)) ||
          results.any(
            (_Data row) =>
                row['status'] == 'imported' &&
                opUndoStrings(row['keys']).isEmpty,
          ),
    };
  }
}

OpUndo libraryImportUndo(
  OpDescribeKit kit, {
  bool sourceOnly = false,
}) => opCustomUndo(
  ownedFields: sourceOnly
      ? const <String>{'importedKeys', 'sourceIds'}
      : const <String>{'importedKeys', 'sourceIds', 'jobIds'},
  aroundRun: (Future<Object?> Function() run, _Data before) async {
    final _Inserts inserted = _Inserts(kit.context.appModel.database);
    final Object? result = await LibraryInsertCapture.run(
      inserted.db,
      run,
      inserted.inserted,
    );
    before.addAll(await inserted.receipt(result, sourceOnly: sourceOnly));
    return result;
  },
  payloadOf: (CtlCall call, _Data before, Object? result) => before,
  describe: (_Data p) =>
      'imported ${_items(p['entries']).length} item(s), ${_items(p['sources']).length} source(s), ${_items(p['jobs']).length} job(s)',
  affectedFields: (_Data p) => <String>{
    if (p['entries'] is! List ||
        p['unverified'] == true ||
        _items(p['entries']).isNotEmpty)
      'importedKeys',
    if (_items(p['sources']).isNotEmpty) 'sourceIds',
    if (_items(p['jobs']).isNotEmpty) 'jobIds',
  },
  restore: ConditionalRestore(
    (_Data payload, Set<String> fields) => _restore(kit, payload, fields),
  ),
);

Future<OpUndoOutcome> _restore(
  OpDescribeKit kit,
  _Data payload,
  Set<String> fields,
) async {
  if (payload['entries'] is! List ||
      payload['sources'] is! List ||
      payload['jobs'] is! List ||
      payload['unverified'] != false) {
    return const OpUndoOutcome.superseded('无法核验原始导入身份');
  }
  final List<_Data> entries = _items(payload['entries']);
  final List<_Data> sources = _items(payload['sources']);
  final List<_Data> jobs = _items(payload['jobs']);
  final FushiDatabase db = kit.context.appModel.database;
  if (entries.isNotEmpty || sources.isNotEmpty) {
    final List<String> video = <String>[];
    final List<String> games = <String>[];
    final Set<String> seen = <String>{};
    for (final _Data entry in entries) {
      final LibraryCtlKey? key = LibraryCtlKey.tryParse('${entry['key']}');
      if (key == null || !seen.add(key.wire)) {
        return const OpUndoOutcome.superseded();
      }
      if (key.store == LibraryCtlStore.video) video.add(key.id);
      if (key.store == LibraryCtlStore.game) games.add(key.id);
    }
    final ConditionalRestore restore = databaseRestore(kit, _restoreRows);
    games.sort();
    Future<bool> run(int index) async {
      if (index < games.length) {
        return GalgameCoverLock.run(games[index], () => run(index + 1));
      }
      return (await restore.restoreIfCurrent(payload, fields)).status ==
          OpUndoStatus.done;
    }

    if (!await StreamVideoUrlImporter.withVideoCreationLock(
      db,
      video,
      () => run(0),
    )) {
      return const OpUndoOutcome.superseded('来源、使用记录或条目已变化');
    }
    if (games.isNotEmpty) await kit.context.appModel.galgameRepo.load();
    for (final _Data source in sources) {
      await SourceFolderAccess.instance.release(source['id']! as int);
    }
    refreshLibraryShelf(kit.context);
  }
  // 队列是独立后端。只有 enqueue 的新建分支签发凭据，去重返回旧任务没有撤销权。
  if (jobs.isNotEmpty && fields.contains('jobIds')) {
    final AudiobookTranscribeImportQueue queue =
        kit.context.appModel.audiobookTranscribeImportQueue;
    await queue.load();
    int cancelled = 0;
    for (final _Data receipt in jobs) {
      final AudiobookTranscribeJob? job = queue.jobs
          .where((AudiobookTranscribeJob j) => j.id == receipt['id'])
          .firstOrNull;
      if (job == null ||
          job.createdAt != receipt['createdAt'] ||
          job.updatedAt != receipt['updatedAt'] ||
          job.isTerminal) {
        continue;
      }
      await queue.cancel(job.id);
      cancelled++;
    }
    if (cancelled != jobs.length) {
      if (cancelled == 0 && entries.isEmpty && sources.isEmpty) {
        return const OpUndoOutcome.superseded();
      }
      return const OpUndoOutcome.partial('保留已经变化的转录任务');
    }
  }
  return const OpUndoOutcome.done();
}

/// 来源版本与条目版本在同一写事务内校验。任何一处不匹配都由 databaseRestore
/// 回滚整批，绝不在撤销时依据来源的最新内容扩大原来的删除集合。
Future<OpUndoOutcome> _restoreRows(
  FushiDatabase db,
  _Data payload,
  Set<String> fields,
) async {
  final List<_Data> entries = _items(payload['entries']);
  final List<_Data> sources = _items(payload['sources']);
  if ((entries.isNotEmpty && !fields.contains('importedKeys')) ||
      (sources.isNotEmpty && !fields.contains('sourceIds'))) {
    return const OpUndoOutcome.superseded();
  }
  final Set<int> sourceIds = <int>{};
  for (final _Data receipt in sources) {
    final int? id = receipt['id'] as int?;
    if (id == null || !sourceIds.add(id)) {
      return const OpUndoOutcome.superseded();
    }
    final MediaSourceRow? source = await db.getMediaSourceById(id);
    if (source == null ||
        source.transport != 'local' ||
        _fingerprint(source.toJson()) != receipt['digest'] ||
        (await db.listAutoMusicSourcesOf(id)).isNotEmpty) {
      return const OpUndoOutcome.superseded();
    }
    final SourceLibraryKind? kind = SourceLibraryKind.tryParse(
      source.mediaKind,
    );
    final int owned = entries.where((_Data e) => e['sourceId'] == id).length;
    final refs = await db.countVideoDownloadReferencesToSource(id);
    if (kind == null ||
        refs.subscriptions != 0 ||
        refs.pendingJobs != 0 ||
        await db.countMediaBySourceId(id, kind) != owned) {
      return const OpUndoOutcome.superseded();
    }
  }
  for (final _Data receipt in entries) {
    if (receipt['sourceId'] != null &&
        !sourceIds.contains(receipt['sourceId'])) {
      return const OpUndoOutcome.superseded();
    }
    if (!await _removeIfCurrent(db, receipt)) {
      return const OpUndoOutcome.superseded();
    }
  }
  for (final int id in sourceIds) {
    if (await db.deleteMediaSource(id) != 1) {
      return const OpUndoOutcome.superseded();
    }
  }
  return const OpUndoOutcome.done();
}

Future<bool> _removeIfCurrent(FushiDatabase db, _Data receipt) async {
  final LibraryCtlKey key = LibraryCtlKey.tryParse('${receipt['key']}')!;
  final String id = key.id;
  final String membership = key.store == LibraryCtlStore.book
      ? '${receipt['uid']}'
      : id;
  if ((await (db.select(db.mediaCollectionItems)
            ..where((t) => t.entryKey.equals(membership))
            ..limit(1))
          .get())
      .isNotEmpty) {
    return false;
  }
  final (MediaKind kind, MediaLinkKind linkKind) = switch (key.store) {
    LibraryCtlStore.book => (MediaKind.epub, MediaLinkKind.book),
    LibraryCtlStore.srt => (MediaKind.srt, MediaLinkKind.audiobook),
    LibraryCtlStore.video => (MediaKind.video, MediaLinkKind.videoEpisode),
    LibraryCtlStore.game => (MediaKind.game, MediaLinkKind.game),
  };
  if ((await db.mediaLinksForEndpoint(
        linkKind,
        id,
        includeRemoved: true,
      )).isNotEmpty ||
      await db.getItemScrapeMeta(kind, membership) != null ||
      (await db.getItemImages(kind, membership)).isNotEmpty) {
    return false;
  }
  switch (key.store) {
    case LibraryCtlStore.book:
      final EpubBookRow? book = await db.getEpubBook(id);
      if (book == null ||
          book.uid != receipt['uid'] ||
          book.importedAt != receipt['importedAt'] ||
          book.sourceId != receipt['sourceId'] ||
          _fingerprint(book.toJson()) != receipt['digest'] ||
          ReaderFushiSource.instance.overrideTitleForBookKey(id) != null ||
          readerSessionRemotes.current.value?.snapshot()?.bookKey == id ||
          await _opened(db, ReaderFushiSource.mediaIdentifierFor(id)) ||
          !await db.canUndoBookInsert(
            id,
            uid: book.uid,
            importedAt: book.importedAt,
          )) {
        return false;
      }
      return await db.deleteEpubBook(id) == 1;
    case LibraryCtlStore.srt:
      final SrtBookRow? row = await db.getSrtBookByUid(id);
      final AudiobookRepository audio = AudiobookRepository(db);
      if (row == null ||
          row.bookKey.isNotEmpty ||
          _fingerprint(row.toJson()) != receipt['digest'] ||
          ReaderFushiSource.instance.overrideTitleForSrtUid(id) != null ||
          await db.getRemoteAudioBinding(id) != null ||
          (await db.getTagsForSrtBook(id)).isNotEmpty ||
          await audio.readPositionMs(id) != 0 ||
          await audio.readPositionUpdatedAtMs(id) != 0 ||
          await _opened(db, ReaderFushiSource.mediaIdentifierForSrtUid(id))) {
        return false;
      }
      return (await SrtBookRepository(db).delete(id)).deleted == 1;
    case LibraryCtlStore.video:
      return StreamVideoUrlImporter(
        VideoBookRepository(db),
      ).revertVideoCreationInTransaction(
        id,
        receipt,
        local: true,
        sourceId: receipt['sourceId'] as int?,
      );
    case LibraryCtlStore.game:
      final GalgameRow? row = await db.getGalgame(id);
      if (row == null ||
          row.playStatus != 0 ||
          row.completedAt != null ||
          _fingerprint(row.toJson()) != receipt['digest'] ||
          await db.hasGalgameSessionsForUndo(id) ||
          (await db.getGalgameSources(id)).isNotEmpty ||
          (await db.getTagsForGame(id)).isNotEmpty) {
        return false;
      }
      return await db.deleteGalgame(id) == 1;
  }
}

Future<bool> _opened(FushiDatabase db, String mediaId) async =>
    (await (db.select(db.mediaOpenHistory)
              ..where((t) => t.mediaId.equals(mediaId))
              ..limit(1))
            .get())
        .isNotEmpty;
