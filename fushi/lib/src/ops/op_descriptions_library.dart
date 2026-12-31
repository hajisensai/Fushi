import 'dart:convert';

import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart' show MangaAiOcrMode;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/video/video_book_repository.dart';

import 'package:fushi/src/media/library_finish_marks.dart';
import 'package:fushi/src/media/video/video_watched_marks.dart'
    show writeBackMediaServerPlayed;
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/ctl_collection_routes.dart'
    show resolveCollectionCtlKeys;
import 'package:fushi/src/ops/ctl_library_manage_routes.dart';
import 'package:fushi/src/ops/ctl_library_shelf.dart';
import 'package:fushi/src/ops/ctl_reader_routes.dart'
    show readerCtlPositionRestore, readerCtlPosition;
import 'package:fushi/src/ops/op_database_restore.dart';
import 'package:fushi/src/ops/op_library_import_restore.dart';
import 'package:fushi/src/ops/op_preference_restore.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart'
    show kCtlSourceKindWireNames, LibraryCtlKey, LibraryCtlStore;
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_task_status.dart';

/// 书库 / 漫画库管理、合集、阅读器、有声书、漫画 OCR、库整理的操作描述（spec `docs/specs/2026-10-26-ai-operations-agent-design.md` §4）。
///
/// 覆盖 `buildLibraryCtlRoutes` 返回的全部路由。撤销在对应存储层核对并还原：
/// - 改值（合集 / 标签 / 来源改名、读完标记、合集定序、阅读位置）= 执行前快照，撤销写回；
/// - 新建（合集、标签、书签、导入、加来源、转录任务）= 删掉 / 取消刚建的那个；
/// - 打 / 摘标签、加 / 移成员 = 按本次变动的成员身份做反向修改；
/// - 库整理直接挂到它已有的 `organize-undo`（[spec §5.3]），不重写。
/// 真删除（条目、合集、标签、书签、收藏句）、重置进度、换封面、有声书换音频 / 字幕、
/// 重新匹配、可能上传给 Google Lens 的 OCR 都撤销不了，标 irreversible。
List<OpDescription> describeLibraryOps(OpDescribeKit kit) => <OpDescription>[
  ..._describeItemOps(kit),
  ..._describeCollectionOps(kit),
  ..._describeTagOps(kit),
  ..._describeShelfMiscOps(kit),
  ..._describeSourceOps(kit),
  ..._describeReaderOps(kit),
  ..._describeAudiobookOps(kit),
  ..._describeMangaOcrOps(kit),
  ..._describeOrganizeOps(kit),
];

// ─────────────────────────────────────────────────────────────────────────
// 通用撤销形态（视频域描述也用；可能值得提进 OpDescribeKit）
// ─────────────────────────────────────────────────────────────────────────

/// 撤销闭包看到的调用范围：路径参数 + 撤销关心的 body 字段（kit 的
/// [OpDescribeKit.snapshotUndo] 只带路径参数，读写要 body 里的定位字段时用这个）。
typedef OpUndoScope = ({Map<String, String> params, Map<String, Object?> body});

/// [opScopedSnapshotUndo] 的 `newValue` 返回它 = 这次执行什么也没改（如 dry-run），
/// 撤销直接算完成。
const String kOpUndoNoop = '__fushi_op_undo_noop__';

OpUndoScope _scopeOf(CtlCall call, List<String> bodyKeys) => (
  params: Map<String, String>.of(call.params),
  body: <String, Object?>{
    for (final String k in bodyKeys)
      if (call.body[k] != null) k: call.body[k],
  },
);

/// 从持久化的撤销载荷里还原 [OpUndoScope]（JSON 往返后类型会松）。
OpUndoScope opUndoScopeFromPayload(Map<String, Object?> payload) => (
  params: <String, String>{
    for (final MapEntry<Object?, Object?> e
        in (payload['params'] as Map? ?? const <Object?, Object?>{}).entries)
      '${e.key}': '${e.value}',
  },
  body: <String, Object?>{
    for (final MapEntry<Object?, Object?> e
        in (payload['body'] as Map? ?? const <Object?, Object?>{}).entries)
      '${e.key}': e.value,
  },
);

/// 给人看的「改前 / 改后」。
String? opUndoDisplay(Object? value) {
  if (value == null || value == kOpUndoNoop) return null;
  final String text = value is String ? value : jsonEncode(value);
  return text.length > 200 ? '${text.substring(0, 200)}…' : text;
}

/// 同时用路径参数与 body 定位实体。展示投影 [compareBy] 不参与冲突判定，
/// 由持有实体的后端在自己的写入边界校验载荷。
OpUndo opScopedSnapshotUndo({
  List<String> bodyKeys = const <String>[],
  required Future<Object?> Function(OpUndoScope scope) read,
  required Set<String> ownedFields,
  OpUndoAroundRun? aroundRun,
  required ConditionalRestore restore,
  required Object? Function(CtlCall call, Object? result) newValue,
  Object? Function(Object? value)? compareBy,
}) {
  Object? project(Object? v) => compareBy == null ? v : compareBy(v);
  return OpUndo(
    aroundRun: aroundRun,
    capture: (CtlCall call) async {
      final OpUndoScope scope = _scopeOf(call, bodyKeys);
      return <String, Object?>{
        'params': scope.params,
        'body': scope.body,
        'old': await read(scope),
      };
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) {
      final Object? after = newValue(call, result);
      return OpUndoRecord(
        payload: <String, Object?>{...before, 'new': after},
        before: opUndoDisplay(project(before['old'])),
        after: after == kOpUndoNoop ? null : opUndoDisplay(project(after)),
      );
    },
    ownedFields: ownedFields,
    restore: ConditionalRestore((
      Map<String, Object?> payload,
      Set<String> fields,
    ) async {
      if (payload['new'] == kOpUndoNoop) return const OpUndoOutcome.done();
      return restore.restoreIfCurrent(payload, fields);
    }),
  );
}

Map<String, Object?> _map(Object? raw) => raw is Map
    ? <String, Object?>{
        for (final MapEntry<Object?, Object?> e in raw.entries)
          '${e.key}': e.value,
      }
    : const <String, Object?>{};

List<Map<String, Object?>> _rows(Object? raw) => <Map<String, Object?>>[
  if (raw is List)
    for (final Object? item in raw)
      if (item is Map) _map(item),
];

/// 结果里 `results` 数组中状态为 [status] 的那一列字段值。
List<String> _resultField(Object? result, String status, String field) =>
    <String>[
      for (final Map<String, Object?> row in _rows(_map(result)['results']))
        if (row['status'] == status && row[field] != null) '${row[field]}',
    ];

// ─────────────────────────────────────────────────────────────────────────
// 路径
// ─────────────────────────────────────────────────────────────────────────

const String _root = '/api/admin/library';
const String _items = '$_root/items';
const String _item = '$_items/:key';
const String _collections = '$_root/collections';
const String _collection = '$_collections/:id';
const String _tags = '$_root/tags';
const String _sources = '$_root/sources';
const String _reader = '$_root/reader';
const String _abTasks = '$_root/audiobook/tasks';
const String _abJobs = '$_root/audiobook/jobs';
const String _ocr = '$_root/ocr';
const String _organize = '$_root/organize';

const String _keyHelp =
    'Library item key "<store>:<id>" (book:/srt:/video:/game:) from library.item.list.';

const OpParam _keyParam = OpParam.string(
  'key',
  description: _keyHelp,
  required: true,
  inPath: true,
);

const OpParam _collectionIdParam = OpParam.string(
  'id',
  description:
      'Collection id from library.collection.list (a positive integer; '
      'media-server series groups not saved as a collection have none).',
  required: true,
  inPath: true,
);

const OpParam _confirmGate = OpParam.userGate(
  'confirm',
  description: 'User confirmed this destructive step.',
);

// ─────────────────────────────────────────────────────────────────────────
// 条目：列 / 查 / 删 / 打开 / 导入 / 最近 / 扫描
// ─────────────────────────────────────────────────────────────────────────

List<OpDescription> _describeItemOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'library.item.list',
    method: 'GET',
    pattern: _items,
    summary:
        'List library items (books, PDFs, manga, audiobooks, videos, games) with '
        'key, kind, title, progress and completion. Hidden modules are skipped.',
    params: <OpParam>[
      OpParam.string(
        'kind',
        description:
            'Comma-separated kinds: book, pdf, manga, audiobook, video, game.',
      ),
      OpParam.string('search', description: 'Title / author search text.'),
      OpParam.integer('limit', description: 'Max items to return.'),
    ],
  ),
  const OpDescription(
    id: 'library.item.get',
    method: 'GET',
    pattern: _item,
    summary:
        'Read one library item: title, format, progress, completion, paths, '
        'source library id and the paired audiobook / book key.',
    params: <OpParam>[_keyParam],
  ),
  const OpDescription(
    id: 'library.item.remove',
    method: 'DELETE',
    pattern: _item,
    summary:
        'Delete a library item (hard delete, like the library page delete '
        'dialog). Optionally also deletes its local audio / video files, its '
        'statistics, and propagates the deletion to synced devices.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      _keyParam,
      OpParam.boolean(
        'everywhere',
        description: 'Also delete on all synced devices.',
      ),
      OpParam.boolean(
        'deleteFiles',
        description:
            'Also delete the local media files on disk (audio / video).',
      ),
      OpParam.boolean(
        'deleteStatistics',
        description: 'Also delete the reading / watching statistics.',
      ),
      _confirmGate,
    ],
  ),
  const OpDescription(
    id: 'library.item.open',
    method: 'POST',
    pattern: '$_item/open',
    summary:
        'Open an item in the app (reader, manga series page, video player or '
        'game detail page) like tapping its card. Navigation only; brings the '
        'main window to the foreground.',
    params: <OpParam>[
      _keyParam,
      OpParam.string(
        'at',
        description:
            'Video: timestamp (seconds, m:ss, h:mm:ss). EPUB: legacy chapter number.',
      ),
      OpParam.integer(
        'chapter',
        description:
            'EPUB chapter / online manga episode to open at (1-based).',
      ),
      OpParam.integer(
        'page',
        description: 'PDF / manga page to open at (1-based).',
      ),
      OpParam.number(
        'progress',
        description: 'EPUB in-chapter percent 0-100 (with chapter).',
      ),
    ],
  ),
  OpDescription(
    id: 'library.item.import',
    method: 'POST',
    pattern: '$_root/import',
    summary:
        'Import files or folders into the library (EPUB / PDF / manga / audio / '
        'video / game exe). Folders of videos or books become source libraries. '
        'Undo removes the imported entries (files on disk are kept).',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.readPath(
        'paths',
        type: OpParamType.stringList,
        description: 'Absolute file or folder paths.',
        required: true,
      ),
      OpParam.string(
        'kind',
        description:
            'Force a kind: book, manga, audiobook, video, game (default: auto).',
      ),
      OpParam.string(
        'duplicate',
        description:
            'When a same-title item exists: skip (default) or suffix (keep both).',
        enumValues: <String>['skip', 'suffix'],
      ),
    ],
    undo: libraryImportUndo(kit),
  ),
  const OpDescription(
    id: 'library.history',
    method: 'GET',
    pattern: '$_root/history',
    summary: 'Recently opened items (books, videos, games), newest first.',
    params: <OpParam>[
      OpParam.integer('limit', description: 'Max items (default 20).'),
    ],
  ),
  OpDescription(
    id: 'library.scan',
    method: 'POST',
    pattern: '$_root/scan',
    summary:
        'Rescan source libraries (folders) for new / changed media, like the '
        'source page "Rescan" button. Does not auto-scrape videos. Each result '
        'has imported = items newly added by this scan; blocked = '
        '"video_scrape_maintenance" means the scan did not start because video '
        'scrape data is being cleaned up (retry later).',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.integer(
        'source',
        description: 'Only this source id (from library.source.list).',
      ),
      OpParam.string(
        'kind',
        description:
            'Only sources of this kind: ${kCtlSourceKindWireNames.join(', ')}.',
        enumValues: kCtlSourceKindWireNames,
      ),
    ],
  ),
];

// ─────────────────────────────────────────────────────────────────────────
// 合集
// ─────────────────────────────────────────────────────────────────────────

/// 合集详情里成员的定序 token：条目键，未知种类退回 `<mediaType>|<entryKey>`
/// （与定序路由认的键同形）。
List<String> _memberTokens(Object? detail) => <String>[
  for (final Map<String, Object?> item in _rows(_map(detail)['items']))
    item['key'] == null
        ? '${item['mediaType']}|${item['entryKey']}'
        : '${item['key']}',
];

Future<Object?> _collectionDetail(OpDescribeKit kit, String id) =>
    kit.callRoute('GET', _collection, params: <String, String>{'id': id});

/// 撤销载荷里「移空自删的合集」的凭据键
/// （[LibraryCtlShelf.captureCollectionForRevival]）；没移空的记录为 null。
const String _kEmptiedCollection = 'emptiedCollection';

/// [LibraryCtlShelf.reviveEmptiedCollection] 的结果 → 撤销结论。
OpUndoOutcome _revivalOutcome(CollectionRevival revival) => switch (revival) {
  CollectionRevival.restored => const OpUndoOutcome.done(),
  CollectionRevival.restoredWithoutAssets => const OpUndoOutcome.partial(
    'the collection is back with its members, tags and links; its own '
    'cover / extra images had already been cleaned up and were not restored',
  ),
  CollectionRevival.superseded => const OpUndoOutcome.superseded(
    'a collection with this name exists again or was deleted since; kept as is',
  ),
  CollectionRevival.unreadable => const OpUndoOutcome.failed(
    'the undo record does not describe the deleted collection',
  ),
};

/// 书架写入只在提交后失效。冲突回滚时不通知 UI。
ConditionalRestore _shelfRestore(
  OpDescribeKit kit,
  Future<OpUndoOutcome> Function(
    FushiDatabase db,
    Map<String, Object?> payload,
    Set<String> fields,
  )
  restore, {
  bool tags = false,
}) => databaseRestore(
  kit,
  restore,
  afterCommit: (Map<String, Object?> _) =>
      refreshLibraryShelf(kit.context, tags: tags),
);

int _scopeId(Map<String, Object?> payload) =>
    int.parse(opUndoScopeFromPayload(payload).params['id']!);

/// 撤销凭据里的合集 id：只认已落库的合集（[persistedCollectionCtlId] 同一条规矩）。
/// 记着负 id（旧版本放进来过的会话级虚拟分组）或读不出 id 的凭据指不到任何确定的
/// 合集——404，由 [OpUndo.revert] 判 `superseded`，外层事务不写任何东西。
int _undoCollectionId(Object? raw) {
  final int? id = raw is int ? raw : int.tryParse('${raw ?? ''}');
  if (id == null || id <= 0) {
    throw const CtlFailure.notFound('撤销记录没有指向一个已保存的合集，保留现状');
  }
  return id;
}

int _undoCollectionScopeId(Map<String, Object?> payload) =>
    _undoCollectionId(opUndoScopeFromPayload(payload).params['id']);

/// 比对的是整份当前顺序，包括未在界面上显示的成员，不能将后来的顺序覆盖掉。例外是上锁
/// 的成员：动手那会儿看不见就没记进凭据，排序时它们留在原槽位，撤销也原样留着。
Future<bool> _restoreOrder(
  FushiDatabase db,
  LibraryCtlShelf shelf,
  int id,
  List<String> expected,
  List<String> previous,
) async {
  final List<MediaCollectionItemRow> items = await db.getCollectionItems(id);
  final List<String> keys = await shelf.memberWireKeys(
    LibraryCtlShelf.memberKeysOf(items),
  );
  final CtlLibraryLookup marks = await CtlLibraryLookup.byMarks(db);
  final Set<String> recorded = expected.toSet();
  final List<({MediaCollectionItemRow row, String key})> rows = [
    for (final (int i, MediaCollectionItemRow row) in items.indexed)
      if (recorded.contains(keys[i]) || !await marks.hidesWire(keys[i]))
        (row: row, key: keys[i]),
  ];
  if (!OpDescribeKit.sameJson(<String>[
        for (final r in rows) r.key,
      ], expected) ||
      previous.length != rows.length ||
      await db.getMediaCollectionById(id) == null) {
    return false;
  }
  if (previous.length > 1) {
    await db.reorderCollectionItems(
      id,
      resolveCollectionCtlKeys(rows, previous),
    );
  }
  return true;
}

OpUndo _collectionOrderUndo(
  OpDescribeKit kit,
  Object? Function(CtlCall call, Object? result) newOrder,
) => opScopedSnapshotUndo(
  read: (OpUndoScope scope) async =>
      _memberTokens(await _collectionDetail(kit, scope.params['id']!)),
  ownedFields: const <String>{'order'},
  restore: _shelfRestore(kit, (
    FushiDatabase db,
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final bool restored =
        fields.contains('order') &&
        await _restoreOrder(
          db,
          libraryUndoShelf(kit.context),
          _undoCollectionScopeId(payload),
          opUndoStrings(payload['new']),
          opUndoStrings(payload['old']),
        );
    return restored
        ? const OpUndoOutcome.done()
        : const OpUndoOutcome.superseded();
  }),
  newValue: newOrder,
);

/// 展示用的 countBooksPerTag 刻意不统计合集，撤销删除必须覆盖全部宿主。
Future<bool> _tagUsed(FushiDatabase db, int id) async =>
    await (db.select(db.tagAssignments)
          ..where((t) => t.tagId.equals(id))
          ..limit(1))
        .getSingleOrNull() !=
    null;

/// 用标签 id 定位，避免标签重命名后同名新建时误删别人的标签。
OpUndo _tagMembershipUndo(
  OpDescribeKit kit, {
  required bool adding,
}) => opCustomUndo(
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
      <String, Object?>{
        'params': call.params,
        'changes': <Object?>[
          for (final Map<String, Object?> row in _rows(_map(result)['results']))
            if (row['status'] == (adding ? 'added' : 'removed')) row,
        ],
      },
  describe: (Map<String, Object?> p) => opUndoDisplay([
    for (final Map<String, Object?> change in _rows(p['changes']))
      change['tag'],
  ]),
  ownedFields: adding
      ? const <String>{'tagAssignments', 'createdTags'}
      : const <String>{'tagAssignments'},
  restore: _shelfRestore(kit, (
    FushiDatabase db,
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    if (!payload.containsKey('changes') || !fields.contains('tagAssignments')) {
      return const OpUndoOutcome.superseded();
    }
    final List<Map<String, Object?>> changes = _rows(payload['changes']);
    if (changes.isEmpty) return const OpUndoOutcome.done();
    final Map<String, String> params = opUndoScopeFromPayload(payload).params;
    final LibraryCtlKey? key = params['key'] == null
        ? null
        : LibraryCtlKey.tryParse(params['key']!);
    final int? collectionId = params['id'] == null
        ? null
        : _undoCollectionId(params['id']);
    final LibraryCtlShelf shelf = libraryUndoShelf(kit.context);
    final Map<int, BookTagRow> tags = {
      for (final BookTagRow row in await db.getAllTags()) row.id: row,
    };
    int count = 0;
    for (final Map<String, Object?> change in changes) {
      final BookTagRow? tag = tags[change['id']];
      if (tag == null || tag.name != change['tag']) continue;
      final List<String> ids = <String>['${tag.id}'];
      final Map<String, Object?> result = adding
          ? await shelf.removeTags(ids, key: key, collectionId: collectionId)
          : await shelf.addTags(ids, key: key, collectionId: collectionId);
      if (_resultField(result, adding ? 'removed' : 'added', 'tag').isEmpty) {
        continue;
      }
      count++;
      if (fields.contains('createdTags') &&
          change['created'] == true &&
          formatLibraryCtlColor(tag.colorValue) == change['color'] &&
          !await _tagUsed(db, tag.id)) {
        await db.deleteTag(tag.id);
      }
    }
    if (count == 0) return const OpUndoOutcome.superseded();
    return count < changes.length
        ? const OpUndoOutcome.partial('部分标签已改变')
        : const OpUndoOutcome.done();
  }, tags: true),
);

const OpParam _tagsParam = OpParam.stringList(
  'tags',
  description: 'Tag names (or ids) from library.tag.list.',
  required: true,
);

List<OpDescription> _describeCollectionOps(
  OpDescribeKit kit,
) => <OpDescription>[
  const OpDescription(
    id: 'library.collection.list',
    method: 'GET',
    pattern: _collections,
    summary:
        'List collections / playlists (id, name, type, visible member count, '
        'whether manually ordered).',
    params: <OpParam>[
      OpParam.string(
        'key',
        description: 'Only collections containing this item key.',
      ),
    ],
  ),
  OpDescription(
    id: 'library.collection.create',
    method: 'POST',
    pattern: _collections,
    summary:
        'Create a collection (reuses an existing one with the same name and '
        'type; then existed=true). Undo deletes it if it is still empty.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string('name', description: 'Collection name.', required: true),
      OpParam.string(
        'type',
        description: 'collection (default) or playlist.',
        enumValues: <String>['collection', 'playlist'],
      ),
    ],
    undo: opCustomUndo(
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{
            'id': '${_map(result)['id']}',
            'existed': _map(result)['existed'] == true,
            'name': _map(result)['name'],
            'type': _map(result)['type'],
          },
      describe: (Map<String, Object?> p) => 'collection ${p['id']}',
      ownedFields: const <String>{'createdCollection'},
      restore: _shelfRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> ownedFields,
      ) async {
        if (!ownedFields.contains('createdCollection')) {
          return const OpUndoOutcome.superseded();
        }
        if (payload['existed'] == true) return const OpUndoOutcome.done();
        final bool deleted = await libraryUndoShelf(kit.context)
            .removeCreatedCollection(
              _undoCollectionId(payload['id']),
              payload['name'] as String?,
              payload['type'] as String?,
            );
        return deleted
            ? const OpUndoOutcome.done()
            : const OpUndoOutcome.superseded();
      }),
    ),
  ),
  const OpDescription(
    id: 'library.collection.get',
    method: 'GET',
    pattern: _collection,
    summary:
        'Collection detail: members in order (item key, title, visible), tags.',
    params: <OpParam>[_collectionIdParam],
  ),
  OpDescription(
    id: 'library.collection.rename',
    method: 'PUT',
    pattern: _collection,
    summary: 'Rename a collection.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _collectionIdParam,
      OpParam.string('name', description: 'New name.', required: true),
    ],
    undo: kit.snapshotUndo(
      read: (Map<String, String> params) async =>
          (await kit.context.appModel.database.getMediaCollectionById(
            int.parse(params['id']!),
          ))?.name,
      newValue: (CtlCall call, Object? result) => _map(result)['name'],
      ownedFields: const <String>{'name'},
      aroundRun: captureDatabaseWrites(kit),
      restore: _shelfRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final int id = _undoCollectionScopeId(payload);
        final MediaCollectionRow? row = await db.getMediaCollectionById(id);
        if (!fields.contains('name') ||
            row == null ||
            row.name != payload['new']) {
          return const OpUndoOutcome.superseded();
        }
        await libraryUndoShelf(
          kit.context,
        ).renameCollection(id, payload['old']! as String);
        return const OpUndoOutcome.done();
      }),
    ),
  ),
  const OpDescription(
    id: 'library.collection.remove',
    method: 'DELETE',
    pattern: _collection,
    summary:
        'Delete a collection (its member references, tags and own cover file; '
        'the items themselves stay in the library).',
    risk: OpRisk.irreversible,
    params: <OpParam>[_collectionIdParam, _confirmGate],
  ),
  OpDescription(
    id: 'library.collection.add',
    method: 'POST',
    pattern: '$_collection/members',
    summary:
        'Add items to a collection (all members must belong to the same library '
        'page: books / manga / videos / games).',
    risk: OpRisk.write,
    params: const <OpParam>[
      _collectionIdParam,
      OpParam.stringList(
        'keys',
        description: 'Item keys from library.item.list.',
        required: true,
      ),
    ],
    undo: opCustomUndo(
      aroundRun: captureDatabaseWrites(kit),
      // 加之前合集是不是空的（刚建的空合集）：撤销把成员移回去会不会移空，取决于它。
      capture: (CtlCall call) async => <String, Object?>{
        'wasEmpty': (await kit.context.appModel.database.getCollectionItems(
          persistedCollectionCtlId(call.params['id']),
        )).isEmpty,
      },
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{
            'id': call.params['id'],
            'added': _resultField(result, 'added', 'key'),
            'wasEmpty': before['wasEmpty'] == true,
          },
      describe: (Map<String, Object?> p) =>
          'added ${opUndoStrings(p['added']).length} member(s)',
      ownedFields: const <String>{'members'},
      affectedFields: opUndoFieldsWhen(
        (Map<String, Object?> p) => opUndoStrings(p['added']).isNotEmpty,
        const <String>{'members'},
      ),
      restore: _shelfRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> ownedFields,
      ) async {
        if (!ownedFields.contains('members')) {
          return const OpUndoOutcome.superseded();
        }
        final List<String> added = opUndoStrings(payload['added']);
        final int id = _undoCollectionId(payload['id']);
        final LibraryCtlShelf shelf = libraryUndoShelf(kit.context);
        // 移回去会把合集移空自删。加之前它就是空的（刚建的空合集）：先记下它，移完在
        // 同一事务里按原 id 找回空合集（标签、作品连接、刮削资料一并回来）。加之前
        // 不是空的却移空了 = 别的成员之后被移走了：合集已经变了，整体回滚、保留现状。
        final Map<String, Object?>? revival = payload['wasEmpty'] == true
            ? await shelf.captureCollectionForRevival(id)
            : null;
        final Map<String, Object?> result = await shelf.removeMembers(
          id,
          <LibraryCtlKey>[
            for (final String key in added) LibraryCtlKey.tryParse(key)!,
          ],
        );
        // 任何一项已被移出也不能只撤销剩下一部分，由外层事务整体回滚。
        if (_resultField(result, 'removed', 'key').length != added.length) {
          return const OpUndoOutcome.superseded('合集或成员已经变化，保留现状');
        }
        if (result['collectionDeleted'] == false) {
          return const OpUndoOutcome.done();
        }
        if (revival == null) {
          return const OpUndoOutcome.superseded('合集或成员已经变化，保留现状');
        }
        return _revivalOutcome(
          await shelf.reviveEmptiedCollection(revival, withMembers: false),
        );
      }),
    ),
  ),
  OpDescription(
    id: 'library.collection.remove-members',
    method: 'DELETE',
    pattern: '$_collection/members',
    summary:
        'Remove items from a collection (the items stay in the library). A '
        'collection emptied this way is deleted automatically; undo brings '
        'it back with its members, tags and work links.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _collectionIdParam,
      OpParam.stringList(
        'keys',
        description: 'Member item keys from library.collection.get.',
        required: true,
      ),
    ],
    undo: opCustomUndo(
      // 前态与移出持同一把写锁：移空自删的合集凭 [_kEmptiedCollection] 里记下的那份
      // 整个找回来，带不带撤销凭据的调用同一种行为（移空就自删）。
      aroundRun: captureDatabaseWrites(kit),
      capture: (CtlCall call) async {
        final String id = call.params['id']!;
        final Object? detail = await _collectionDetail(kit, id);
        return <String, Object?>{
          'order': _memberTokens(detail),
          'manualOrder': _map(detail)['manualOrder'] == true,
          _kEmptiedCollection: await libraryUndoShelf(
            kit.context,
          ).captureCollectionForRevival(persistedCollectionCtlId(id)),
        };
      },
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) {
        final bool emptied = _map(result)['collectionDeleted'] == true;
        return <String, Object?>{
          ...before,
          // 没移空就用不上，不让每条记录都背一份合集快照。
          _kEmptiedCollection: emptied ? before[_kEmptiedCollection] : null,
          'id': call.params['id'],
          'removed': _resultField(result, 'removed', 'key'),
          'collectionDeleted': emptied,
        };
      },
      describe: (Map<String, Object?> p) => p['collectionDeleted'] == true
          ? 'removed ${opUndoStrings(p['removed']).length} member(s); the '
                'emptied collection was deleted'
          : 'removed ${opUndoStrings(p['removed']).length} member(s)',
      ownedFields: const <String>{'members', 'order', 'collection'},
      // 重建合集是比放回成员更大的写入：只有这次确实移空了的记录才带这项授权。
      affectedFields: (Map<String, Object?> p) =>
          opUndoStrings(p['removed']).isEmpty
          ? const <String>{}
          : <String>{
              'members',
              'order',
              if (p['collectionDeleted'] == true) 'collection',
            },
      restore: _shelfRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> ownedFields,
      ) async {
        final List<String> removed = opUndoStrings(payload['removed']);
        final LibraryCtlShelf shelf = libraryUndoShelf(kit.context);
        if (payload['collectionDeleted'] == true) {
          if (!ownedFields.contains('collection')) {
            return const OpUndoOutcome.superseded();
          }
          // 条件撤销之前的记录没有这份凭据：合集已经没了，无从原样找回。
          if (payload[_kEmptiedCollection] == null) {
            return const OpUndoOutcome.failed(
              'the collection was deleted automatically when it became empty',
            );
          }
          return _revivalOutcome(
            await shelf.reviveEmptiedCollection(payload[_kEmptiedCollection]),
          );
        }
        final int id = _undoCollectionId(payload['id']);
        final List<String> order = opUndoStrings(payload['order']);
        final List<String> remaining = order
            .where((String key) => !removed.contains(key))
            .toList();
        final List<String> current = await shelf.memberWireKeys(
          LibraryCtlShelf.memberKeysOf(await db.getCollectionItems(id)),
        );
        if (removed.any(current.contains)) {
          return const OpUndoOutcome.superseded();
        }
        final bool restoreOrder =
            ownedFields.contains('order') && payload['manualOrder'] == true;
        if (restoreOrder && !OpDescribeKit.sameJson(current, remaining)) {
          return const OpUndoOutcome.superseded();
        }
        final Map<String, Object?> result = await shelf.addMembers(
          id,
          <LibraryCtlKey>[
            for (final String key in removed) LibraryCtlKey.tryParse(key)!,
          ],
        );
        if (_resultField(result, 'added', 'key').length != removed.length) {
          return const OpUndoOutcome.superseded();
        }
        if (restoreOrder &&
            !await _restoreOrder(db, shelf, id, <String>[
              ...remaining,
              ...removed,
            ], order)) {
          return const OpUndoOutcome.superseded();
        }
        return const OpUndoOutcome.done();
      }),
    ),
  ),
  const OpDescription(
    id: 'library.collection.cover',
    method: 'PUT',
    pattern: '$_collection/cover',
    summary:
        'Set a collection\'s own cover from a local image or an http(s) URL, or '
        'reset it (fall back to member covers). The previous own cover file is '
        'replaced.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      _collectionIdParam,
      OpParam.readPath('path', description: 'Absolute local image path.'),
      OpParam.remoteUrl('url', description: 'http(s) image URL.'),
      OpParam.boolean('reset', description: 'Clear the own cover.'),
    ],
  ),
  OpDescription(
    id: 'library.collection.tag',
    method: 'POST',
    pattern: '$_collection/tags',
    summary: 'Add tags to a collection.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _collectionIdParam,
      _tagsParam,
      OpParam.boolean(
        'create',
        description: 'Create tags that do not exist yet.',
      ),
    ],
    undo: _tagMembershipUndo(kit, adding: true),
  ),
  OpDescription(
    id: 'library.collection.untag',
    method: 'DELETE',
    pattern: '$_collection/tags',
    summary: 'Remove tags from a collection.',
    risk: OpRisk.write,
    params: const <OpParam>[_collectionIdParam, _tagsParam],
    undo: _tagMembershipUndo(kit, adding: false),
  ),
  OpDescription(
    id: 'library.collection.order',
    method: 'PUT',
    pattern: '$_collection/order',
    summary:
        'Manually reorder collection members: listed keys take the listed order, '
        'unlisted members keep their slots. Switches the collection to manual order.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _collectionIdParam,
      OpParam.stringList(
        'keys',
        description:
            'Member keys in the wanted order (library.collection.get).',
        required: true,
      ),
    ],
    undo: _collectionOrderUndo(
      kit,
      (CtlCall call, Object? result) => _memberTokens(result),
    ),
  ),
  OpDescription(
    id: 'library.collection.sort',
    method: 'POST',
    pattern: '$_collection/sort',
    summary:
        'One-key sort of collection members by title, import time, or AI (uses '
        'the LLM assigned to collection sorting). dryRun only previews.',
    risk: OpRisk.write,
    aiUses: const <OpAiUse>[
      OpAiUse.primary('collectionOrder', when: _sortsByAi),
    ],
    params: const <OpParam>[
      _collectionIdParam,
      OpParam.string(
        'by',
        description: 'title, imported or ai.',
        required: true,
        enumValues: <String>['title', 'imported', 'ai'],
      ),
      OpParam.boolean('dryRun', description: 'Preview without saving.'),
    ],
    undo: _collectionOrderUndo(kit, (CtlCall call, Object? result) {
      final Map<String, Object?> r = _map(result);
      if (r['persisted'] != true) return kOpUndoNoop;
      return <String>[
        for (final Map<String, Object?> row in _rows(r['order']))
          '${row['key']}',
      ];
    }),
  ),
];

// ─────────────────────────────────────────────────────────────────────────
// 标签
// ─────────────────────────────────────────────────────────────────────────

const OpParam _tagIdParam = OpParam.string(
  'id',
  description: 'Tag id from library.tag.list.',
  required: true,
  inPath: true,
);

List<OpDescription> _describeTagOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'library.tag.list',
    method: 'GET',
    pattern: _tags,
    summary: 'List tags with id, name, color and usage count.',
  ),
  OpDescription(
    id: 'library.tag.create',
    method: 'POST',
    pattern: _tags,
    summary: 'Create a tag. Undo deletes it while it is still unused.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string('name', description: 'Tag name.', required: true),
      OpParam.string('color', description: 'Color #RRGGBB (optional).'),
    ],
    undo: opCustomUndo(
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          _map(result),
      describe: (Map<String, Object?> p) => 'tag ${p['id']}',
      ownedFields: const <String>{'createdTag'},
      restore: _shelfRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        if (!fields.contains('createdTag')) {
          return const OpUndoOutcome.superseded();
        }
        final int id = int.parse('${payload['id']}');
        final BookTagRow? row = (await db.getAllTags())
            .where((BookTagRow t) => t.id == id)
            .firstOrNull;
        if (row == null ||
            row.name != payload['name'] ||
            formatLibraryCtlColor(row.colorValue) != payload['color'] ||
            await _tagUsed(db, id)) {
          return const OpUndoOutcome.superseded();
        }
        await db.deleteTag(id);
        return const OpUndoOutcome.done();
      }, tags: true),
    ),
  ),
  OpDescription(
    id: 'library.tag.edit',
    method: 'PUT',
    pattern: '$_tags/:id',
    summary: 'Rename a tag and / or change its color.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _tagIdParam,
      OpParam.string('name', description: 'New name.'),
      OpParam.string('color', description: 'New color #RRGGBB.'),
    ],
    undo: opScopedSnapshotUndo(
      read: (OpUndoScope scope) async {
        final Map<String, Object?> tag =
            _rows(_map(await kit.callRoute('GET', _tags))['tags']).firstWhere(
              (Map<String, Object?> t) => '${t['id']}' == scope.params['id'],
              orElse: () => throw CtlFailure.notFound(
                'tag ${scope.params['id']} is gone',
              ),
            );
        return <String, Object?>{'name': tag['name'], 'color': tag['color']};
      },
      ownedFields: const <String>{'name', 'color'},
      aroundRun: captureDatabaseWrites(kit),
      newValue: (CtlCall call, Object? result) => <String, Object?>{
        if (call.optString('name') != null) 'name': _map(result)['name'],
        if (call.optString('color') != null) 'color': _map(result)['color'],
      },
      restore: _shelfRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final int id = _scopeId(payload);
        final Map<String, Object?> previous = _map(payload['old']);
        final Map<String, Object?> expected = _map(payload['new']);
        // 旧凭据存整行，只有值发生变化的字段才属于原操作。
        final Set<String> changed = fields
            .where(
              (String field) =>
                  expected.containsKey(field) &&
                  previous.containsKey(field) &&
                  expected[field] != previous[field],
            )
            .toSet();
        if (changed.isEmpty) return const OpUndoOutcome.done();
        final BookTagRow? row = (await db.getAllTags())
            .where((BookTagRow t) => t.id == id)
            .firstOrNull;
        if (row == null ||
            (changed.contains('name') && row.name != expected['name']) ||
            (changed.contains('color') &&
                formatLibraryCtlColor(row.colorValue) != expected['color'])) {
          return const OpUndoOutcome.superseded();
        }
        await libraryUndoShelf(kit.context).updateTag(
          id,
          name: changed.contains('name') ? previous['name'] as String? : null,
          color: changed.contains('color')
              ? parseLibraryCtlColor('${previous['color']}')
              : null,
        );
        return const OpUndoOutcome.done();
      }, tags: true),
    ),
  ),
  const OpDescription(
    id: 'library.tag.remove',
    method: 'DELETE',
    pattern: '$_tags/:id',
    summary: 'Delete a tag everywhere (all items and collections lose it).',
    risk: OpRisk.irreversible,
    params: <OpParam>[_tagIdParam, _confirmGate],
  ),
  const OpDescription(
    id: 'library.item.tags',
    method: 'GET',
    pattern: '$_item/tags',
    summary: 'Tags of one library item.',
    params: <OpParam>[_keyParam],
  ),
  OpDescription(
    id: 'library.item.tag',
    method: 'POST',
    pattern: '$_item/tags',
    summary: 'Add tags to a library item.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _keyParam,
      _tagsParam,
      OpParam.boolean(
        'create',
        description: 'Create tags that do not exist yet.',
      ),
    ],
    undo: _tagMembershipUndo(kit, adding: true),
  ),
  OpDescription(
    id: 'library.item.untag',
    method: 'DELETE',
    pattern: '$_item/tags',
    summary: 'Remove tags from a library item.',
    risk: OpRisk.write,
    params: const <OpParam>[_keyParam, _tagsParam],
    undo: _tagMembershipUndo(kit, adding: false),
  ),
];

// ─────────────────────────────────────────────────────────────────────────
// 书签 / 收藏句 / 改名 / 封面 / 读完 / 重置
// ─────────────────────────────────────────────────────────────────────────

ConditionalRestore _restoreTitle(OpDescribeKit kit) {
  final ConditionalRestore video = databaseRestore(kit, (
    FushiDatabase db,
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final LibraryCtlKey key = LibraryCtlKey.tryParse(
      opUndoScopeFromPayload(payload).params['key']!,
    )!;
    final VideoBookRepository repo = VideoBookRepository(db);
    final VideoBookRow? row = await repo.getByBookUid(key.id);
    if (!fields.contains('title') ||
        row == null ||
        row.title != _map(payload['new'])['title']) {
      return const OpUndoOutcome.superseded();
    }
    await repo.updateTitle(key.id, _map(payload['old'])['title']! as String);
    return const OpUndoOutcome.done();
  });
  final ConditionalRestore book = preferenceRestore(kit, (
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final OpUndoScope scope = opUndoScopeFromPayload(payload);
    final Map<String, Object?> before = _map(payload['old']);
    if (!fields.contains('title')) return const OpUndoOutcome.superseded();
    if (!before.containsKey('overrideTitle')) {
      return const OpUndoOutcome.superseded();
    }
    await restoreBookTitleOverride(
      kit.context,
      scope.params['key']!,
      before['overrideTitle'] as String?,
    );
    return const OpUndoOutcome.done();
  });
  return ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final bool isVideo = opUndoScopeFromPayload(
      payload,
    ).params['key']!.startsWith('video:');
    final OpUndoOutcome result = await (isVideo ? video : book)
        .restoreIfCurrent(payload, fields);
    if (!isVideo && result.status == OpUndoStatus.done) {
      refreshLibraryShelf(kit.context);
    }
    return result;
  });
}

Future<Map<String, Object?>> _completionSnapshot(
  CtlLibraryLookup lookup,
  String wire,
) async {
  final LibraryCtlKey key = LibraryCtlKey.tryParse(wire)!;
  if (key.store == LibraryCtlStore.video) {
    final VideoBookRow? row = await lookup.video(key.id);
    if (row == null) throw CtlFailure.notFound(wire);
    return <String, Object?>{
      'completed': row.completedAt != null,
      'completedAt': row.completedAt?.millisecondsSinceEpoch,
      'positionMs': row.lastPositionMs,
    };
  }
  final String? bookKey = key.store == LibraryCtlStore.srt
      ? (await lookup.srt(key.id))?.bookKey
      : key.id;
  if (bookKey == null || bookKey.isEmpty) throw CtlFailure.notFound(wire);
  final EpubBookRow? row = await lookup.book(bookKey);
  if (row == null) throw CtlFailure.notFound(wire);
  return <String, Object?>{
    'bookKey': bookKey,
    'completed': row.completedAt != null,
    'completedAt': row.completedAt?.millisecondsSinceEpoch,
    'completedStampAt': row.completedStampAt,
  };
}

/// 恢复阅读 / 观看断点只写本地库。追番和媒体服务器回写须等主库提交。
ConditionalRestore _restoreCompletion(OpDescribeKit kit) => databaseRestore(
  kit,
  (FushiDatabase db, Map<String, Object?> payload, Set<String> fields) async {
    final String wire = opUndoScopeFromPayload(payload).params['key']!;
    final LibraryCtlKey key = LibraryCtlKey.tryParse(wire)!;
    final Map<String, Object?> previous = _map(payload['old']);
    final Map<String, Object?> expected = _map(payload['new']);
    final Map<String, Object?> current = await _completionSnapshot(
      CtlLibraryLookup.ignoringLock(db),
      wire,
    );
    if (!fields.contains('completedAt') ||
        !previous.containsKey('completedAt') ||
        !expected.containsKey('completed') ||
        (key.store == LibraryCtlStore.video &&
            !expected.containsKey('positionMs')) ||
        current['bookKey'] != previous['bookKey'] ||
        current.keys.any(
          (String field) =>
              expected.containsKey(field) && current[field] != expected[field],
        )) {
      return const OpUndoOutcome.superseded();
    }
    final int? at = previous['completedAt'] as int?;
    final DateTime? completedAt = at == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(at);
    if (key.store == LibraryCtlStore.video && fields.contains('positionMs')) {
      await VideoBookRepository(db).restoreWatchState(
        key.id,
        completedAt: completedAt,
        positionMs: previous['positionMs']! as int,
      );
    } else {
      await setBooksFinished(
        db: db,
        tracking: LibraryFinishTracking.none, // 事务提交后由 afterCommit 通知。
        bookKeys: <String>[previous['bookKey']! as String],
        finished: completedAt != null,
        now: completedAt,
      );
    }
    return const OpUndoOutcome.done();
  },
  afterCommit: (Map<String, Object?> payload) async {
    refreshLibraryShelf(kit.context);
    final LibraryCtlKey key = LibraryCtlKey.tryParse(
      opUndoScopeFromPayload(payload).params['key']!,
    )!;
    final Map<String, Object?> previous = _map(payload['old']);
    final bool completed = previous['completedAt'] != null;
    final FushiDatabase db = kit.context.appModel.database;
    if (key.store == LibraryCtlStore.video) {
      final VideoBookRow? row = await db.getVideoBookByBookUid(key.id);
      if (row == null ||
          row.completedAt?.millisecondsSinceEpoch != previous['completedAt']) {
        return;
      }
      if (completed) {
        await kit.context.appModel.libraryFinishTracking.onVideosWatched(
          <String>[key.id],
        );
      }
      await writeBackMediaServerPlayed(
        db: db,
        rows: <VideoBookRow>[row],
        played: completed,
      );
    } else if (completed) {
      await kit.context.appModel.libraryFinishTracking.onBooksFinished(<String>[
        previous['bookKey']! as String,
      ]);
    }
  },
);

List<OpDescription> _describeShelfMiscOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'library.bookmark.list',
    method: 'GET',
    pattern: '$_item/bookmarks',
    summary: 'Bookmarks of a book / PDF / manga / audiobook.',
    params: <OpParam>[_keyParam],
  ),
  OpDescription(
    id: 'library.bookmark.add',
    method: 'POST',
    pattern: '$_item/bookmarks',
    summary:
        'Add a bookmark: EPUB by chapter (+ in-chapter progress), PDF / local '
        'manga by page.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _keyParam,
      OpParam.integer('chapter', description: 'EPUB chapter (1-based).'),
      OpParam.integer('page', description: 'PDF / manga page (1-based).'),
      OpParam.number('progress', description: 'EPUB in-chapter percent 0-100.'),
      OpParam.string('label', description: 'Bookmark label.'),
    ],
    undo: opCustomUndo(
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          _map(result),
      describe: (Map<String, Object?> p) => 'bookmark ${p['id']}',
      ownedFields: const <String>{'createdBookmark'},
      restore: databaseRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        if (!fields.contains('createdBookmark')) {
          return const OpUndoOutcome.superseded();
        }
        final bool deleted = await libraryUndoShelf(
          kit.context,
        ).removeCreatedBookmark(int.parse('${payload['id']}'), payload);
        return deleted
            ? const OpUndoOutcome.done()
            : const OpUndoOutcome.superseded();
      }),
    ),
  ),
  const OpDescription(
    id: 'library.bookmark.remove',
    method: 'DELETE',
    pattern: '$_root/bookmarks/:id',
    summary: 'Delete a bookmark.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'id',
        description: 'Bookmark id from library.bookmark.list.',
        required: true,
        inPath: true,
      ),
    ],
  ),
  const OpDescription(
    id: 'library.favorite.list',
    method: 'GET',
    pattern: '$_root/favorites',
    summary: 'Favorite sentences (optionally of one item).',
    params: <OpParam>[
      OpParam.string('key', description: 'Only favorites of this item key.'),
      OpParam.integer('limit', description: 'Max rows.'),
    ],
  ),
  const OpDescription(
    id: 'library.favorite.remove',
    method: 'DELETE',
    pattern: '$_root/favorites/:id',
    summary: 'Delete one favorite sentence.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'id',
        description: 'Favorite id from library.favorite.list.',
        required: true,
        inPath: true,
      ),
    ],
  ),
  const OpDescription(
    id: 'library.favorite.clear',
    method: 'POST',
    pattern: '$_root/favorites/clear',
    summary: 'Delete all favorite sentences.',
    risk: OpRisk.irreversible,
    params: <OpParam>[_confirmGate],
  ),
  const OpDescription(
    id: 'library.favorite.export',
    method: 'POST',
    pattern: '$_root/favorites/export',
    summary:
        'Export favorite sentences to a file (markdown / txt / csv / json). '
        'Overwrites the target file.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.writePath(
        'path',
        description: 'Absolute output file path.',
        required: true,
      ),
      OpParam.string(
        'format',
        description: 'markdown (default), md, txt, csv or json.',
        enumValues: <String>['markdown', 'md', 'txt', 'csv', 'json'],
      ),
      OpParam.string('key', description: 'Only favorites of this item key.'),
      OpParam.boolean('dedupe', description: 'Drop duplicate sentences.'),
    ],
  ),
  OpDescription(
    id: 'library.item.rename',
    method: 'PUT',
    pattern: '$_item/title',
    summary:
        'Rename a book / audiobook (display-name override; reset=true restores '
        'the original) or a video (changes its title).',
    risk: OpRisk.write,
    params: const <OpParam>[
      _keyParam,
      OpParam.string('title', description: 'New title.'),
      OpParam.boolean(
        'reset',
        description: 'Books only: clear the override, show the original title.',
      ),
    ],
    undo: opScopedSnapshotUndo(
      read: (OpUndoScope scope) =>
          captureLibraryTitle(kit.context, scope.params['key']!),
      ownedFields: const <String>{'title'},
      aroundRun: capturePreferenceWrites(kit),
      restore: _restoreTitle(kit),
      newValue: (CtlCall call, Object? result) => <String, Object?>{
        'title': _map(result)['title'],
      },
      compareBy: (Object? v) => _map(v)['title'],
    ),
  ),
  const OpDescription(
    id: 'library.item.cover',
    method: 'PUT',
    pattern: '$_item/cover',
    summary:
        'Replace an item\'s cover with a local image or an http(s) URL (books: '
        'reset=true clears the override). The previous override file is replaced.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      _keyParam,
      OpParam.readPath('path', description: 'Absolute local image path.'),
      OpParam.remoteUrl('url', description: 'http(s) image URL.'),
      OpParam.boolean('reset', description: 'Books only: clear the override.'),
    ],
  ),
  OpDescription(
    id: 'library.item.complete',
    method: 'PUT',
    pattern: '$_item/completed',
    summary:
        'Mark a book / audiobook as finished or not finished, or a video as '
        'watched / unwatched (videos: both clear the resume point; media-server '
        'items are also updated on the server). Undo restores the video\'s '
        'previous watched state and resume point.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _keyParam,
      OpParam.boolean(
        'completed',
        description: 'true = finished.',
        required: true,
      ),
      OpParam.integer(
        'positionMs',
        description:
            'Videos only: restore this resume point (ms) instead of clearing '
            'it (used by undo).',
      ),
      OpParam.integer(
        'completedAt',
        description:
            'Videos only, with positionMs: the finish time (epoch ms) to '
            'restore when completed=true.',
      ),
    ],
    undo: opScopedSnapshotUndo(
      read: (OpUndoScope scope) => _completionSnapshot(
        CtlLibraryLookup(kit.context.appModel.database),
        scope.params['key']!,
      ),
      ownedFields: const <String>{'completedAt', 'positionMs'},
      restore: _restoreCompletion(kit),
      newValue: (CtlCall call, Object? result) => _map(result),
    ),
  ),
  const OpDescription(
    id: 'library.item.reset',
    method: 'POST',
    pattern: '$_item/reset',
    summary:
        'Reset reading / watching progress to the start and clear "finished"; '
        'stats=last also removes the last session, stats=all all study records.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      _keyParam,
      OpParam.string(
        'stats',
        description: 'keep (default), last or all.',
        enumValues: <String>['keep', 'last', 'all'],
      ),
      _confirmGate,
    ],
  ),
];

// ─────────────────────────────────────────────────────────────────────────
// 来源库
// ─────────────────────────────────────────────────────────────────────────

List<OpDescription> _describeSourceOps(OpDescribeKit kit) => <OpDescription>[
  OpDescription(
    id: 'library.source.list',
    method: 'GET',
    pattern: _sources,
    summary:
        'List source libraries (scanned folders): id, label, kind, path, last '
        'scan. totalCount = items the source owns now; mediaCount = items the '
        'last scan newly imported (0 after a rescan that found nothing new).',
    params: <OpParam>[
      OpParam.string(
        'kind',
        description: 'One of: ${kCtlSourceKindWireNames.join(', ')}.',
        enumValues: kCtlSourceKindWireNames,
      ),
    ],
  ),
  OpDescription(
    id: 'library.source.add',
    method: 'POST',
    pattern: _sources,
    summary:
        'Register a local folder as a source library and scan it. Undo removes '
        'the source and the entries it imported (files on disk are kept).',
    risk: OpRisk.write,
    params: <OpParam>[
      OpParam.readPath(
        'path',
        description: 'Absolute folder path.',
        required: true,
      ),
      OpParam.string(
        'kind',
        description: 'One of: ${kCtlSourceKindWireNames.join(', ')}.',
        required: true,
        enumValues: kCtlSourceKindWireNames,
      ),
    ],
    undo: libraryImportUndo(kit, sourceOnly: true),
  ),
  OpDescription(
    id: 'library.source.rename',
    method: 'PUT',
    pattern: '$_sources/:id',
    summary: 'Rename a source library.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Source id from library.source.list.',
        required: true,
        inPath: true,
      ),
      OpParam.string('label', description: 'New label.', required: true),
    ],
    undo: kit.snapshotUndo(
      read: (Map<String, String> params) async =>
          (await kit.context.appModel.database.getMediaSourceById(
            int.parse(params['id']!),
          ))?.label,
      ownedFields: const <String>{'label'},
      aroundRun: captureDatabaseWrites(kit),
      restore: databaseRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final int id = _scopeId(payload);
        final MediaSourceRow? row = await db.getMediaSourceById(id);
        if (!fields.contains('label') ||
            row == null ||
            row.label != payload['new']) {
          return const OpUndoOutcome.superseded();
        }
        await db.updateMediaSourceLabel(id, payload['old']! as String);
        return const OpUndoOutcome.done();
      }),
      newValue: (CtlCall call, Object? result) => _map(result)['label'],
    ),
  ),
  const OpDescription(
    id: 'library.source.remove',
    method: 'DELETE',
    pattern: '$_sources/:id',
    summary:
        'Remove a source library (its entries stay; video download '
        'subscriptions move to migrateTo or are disabled).',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'id',
        description: 'Source id from library.source.list.',
        required: true,
        inPath: true,
      ),
      OpParam.integer(
        'migrateTo',
        description: 'Another video source id to move downloads to.',
      ),
      _confirmGate,
    ],
  ),
];

// ─────────────────────────────────────────────────────────────────────────
// 阅读会话遥控
// ─────────────────────────────────────────────────────────────────────────

/// 翻页 / 跳转会覆盖续读位置：撤销把阅读器跳回执行前的位置。
OpUndo _readerPositionUndo(OpDescribeKit kit) => opScopedSnapshotUndo(
  read: (OpUndoScope scope) => kit.callRoute('GET', _reader),
  ownedFields: const <String>{'page', 'chapter', 'chapterProgress', 'percent'},
  restore: readerCtlPositionRestore(),
  newValue: (CtlCall call, Object? result) => result,
  compareBy: readerCtlPosition,
);

List<OpDescription> _describeReaderOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'library.reader.status',
    method: 'GET',
    pattern: _reader,
    summary:
        'State of the open reader (EPUB / PDF / manga): book key, chapter, page, '
        'progress. active=false when no reader is open.',
  ),
  OpDescription(
    id: 'library.reader.turn',
    method: 'POST',
    pattern: '$_reader/turn',
    summary:
        'Turn pages in the open reader (moves the saved reading position). '
        'Needs a reader open in the app window.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'direction',
        description: 'next (default) or prev.',
        enumValues: <String>['next', 'prev'],
      ),
      OpParam.integer('count', description: 'Pages to turn, 1-50.'),
    ],
    undo: _readerPositionUndo(kit),
  ),
  OpDescription(
    id: 'library.reader.goto',
    method: 'POST',
    pattern: '$_reader/goto',
    summary:
        'Jump in the open reader: EPUB by chapter (+progress) or whole-book '
        'percent, PDF by page, manga by page (online works also by chapter). '
        'Moves the saved reading position. Give exactly one of chapter / page / percent.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.integer(
        'chapter',
        description: 'Chapter / episode number (1-based).',
      ),
      OpParam.integer('page', description: 'Page number (1-based).'),
      OpParam.number('percent', description: 'EPUB whole-book percent 0-100.'),
      OpParam.number(
        'progress',
        description: 'EPUB in-chapter percent 0-100 (with chapter).',
      ),
    ],
    undo: _readerPositionUndo(kit),
  ),
];

// ─────────────────────────────────────────────────────────────────────────
// 有声书
// ─────────────────────────────────────────────────────────────────────────

const OpParam _taskIdParam = OpParam.string(
  'id',
  description: 'Task id from library.audiobook.tasks.',
  required: true,
  inPath: true,
);

const OpParam _jobIdParam = OpParam.string(
  'id',
  description: 'Transcription job id from library.audiobook.jobs.',
  required: true,
  inPath: true,
);

List<OpDescription> _describeAudiobookOps(OpDescribeKit kit) {
  return <OpDescription>[
    OpDescription(
      id: 'library.audiobook.attach',
      method: 'POST',
      pattern: '$_item/audiobook',
      summary:
          'Attach or replace audiobook audio and / or subtitle on an EPUB / PDF '
          'book or subtitle book (replaces the stored audio / cues). For a '
          'subtitle book, append=true adds the audio after the current audio '
          'instead. Returns a task id.',
      risk: OpRisk.irreversible,
      longRunning: true,
      taskIdOf: opTaskIdFromId,
      taskStatus: (String id) => opAudiobookTaskStatus(kit, id),
      params: const <OpParam>[
        _keyParam,
        OpParam.readPath(
          'audio',
          type: OpParamType.stringList,
          description: 'Absolute audio file paths.',
        ),
        OpParam.readPath(
          'subtitle',
          type: OpParamType.stringList,
          description:
              'One absolute subtitle file path (srt / vtt / ass / lrc…).',
        ),
        OpParam.boolean(
          'append',
          description:
              'Subtitle books only: put audio after the current audio and keep '
              'everything already there. subtitle is required and covers only '
              'the added audio (times start at 0).',
        ),
        OpParam.boolean('wait', description: 'Wait until the task finishes.'),
      ],
    ),
    OpDescription(
      id: 'library.audiobook.rematch',
      method: 'POST',
      pattern: '$_item/audiobook/rematch',
      summary:
          'Re-match audiobook subtitle cues to the book text (rewrites the '
          'stored alignment). Returns a task id.',
      risk: OpRisk.irreversible,
      longRunning: true,
      taskIdOf: opTaskIdFromId,
      taskStatus: (String id) => opAudiobookTaskStatus(kit, id),
      params: const <OpParam>[
        _keyParam,
        OpParam.integer('window', description: 'Search window (cues).'),
        OpParam.number(
          'threshold',
          description: 'Similarity threshold in (0, 1].',
        ),
        OpParam.boolean('wait', description: 'Wait until the task finishes.'),
      ],
    ),
    OpDescription(
      id: 'library.audiobook.tasks',
      method: 'GET',
      pattern: _abTasks,
      summary: 'Attach / rematch tasks of this app run.',
    ),
    OpDescription(
      id: 'library.audiobook.task',
      method: 'GET',
      pattern: '$_abTasks/:id',
      summary: 'One attach / rematch task (wait=true waits until it ends).',
      params: const <OpParam>[
        _taskIdParam,
        OpParam.boolean('wait', description: 'Wait until it finishes.'),
      ],
    ),
    OpDescription(
      id: 'library.audiobook.task-cancel',
      method: 'POST',
      pattern: '$_abTasks/:id/cancel',
      summary: 'Cancel an attach / rematch task before it starts writing.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[_taskIdParam],
    ),
    OpDescription(
      id: 'library.audiobook.jobs',
      method: 'GET',
      pattern: _abJobs,
      summary: 'On-device transcription jobs (queue persists across restarts).',
    ),
    OpDescription(
      id: 'library.audiobook.transcribe',
      method: 'POST',
      pattern: _abJobs,
      summary:
          'Queue on-device transcription of audio files: with a text file the '
          'result is aligned to it, with into= it is attached to an existing '
          'book, otherwise it becomes a subtitle book. Undo cancels the job.',
      risk: OpRisk.write,
      longRunning: true,
      taskIdOf: opTaskIdFromId,
      taskStatus: (String id) => opAudiobookJobTaskStatus(kit, id),
      params: const <OpParam>[
        OpParam.readPath(
          'audio',
          type: OpParamType.stringList,
          description: 'Absolute audio file paths, in order.',
          required: true,
        ),
        OpParam.readPath(
          'text',
          type: OpParamType.stringList,
          description: 'One absolute text / EPUB file to align to.',
        ),
        OpParam.string(
          'into',
          description: 'Attach to this existing book key (book: / srt:).',
        ),
        OpParam.string('title', description: 'Title for the new book.'),
      ],
      undo: opCustomUndo(
        capture: (CtlCall call) async => <String, Object?>{
          'before': <String>[
            for (final Map<String, Object?> job in _rows(
              _map(await kit.callRoute('GET', _abJobs))['jobs'],
            ))
              '${job['id']}',
          ],
        },
        payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) {
          final String id = '${_map(result)['id']}';
          return <String, Object?>{
            'id': id,
            'preexisting': opUndoStrings(before['before']).contains(id),
          };
        },
        describe: (Map<String, Object?> p) => 'transcription job ${p['id']}',
        ownedFields: const <String>{'jobId'},
        restore: ConditionalRestore((
          Map<String, Object?> payload,
          Set<String> ownedFields,
        ) async {
          if (!ownedFields.contains('jobId')) {
            return const OpUndoOutcome.superseded();
          }
          // 队列把同一组音频去重成已有任务：那就不是这次排的，撤销不碰它。
          if (payload['preexisting'] == true) {
            return const OpUndoOutcome.done();
          }
          final Map<String, String> params = <String, String>{
            'id': '${payload['id']}',
          };
          await kit.callRoute('POST', '$_abJobs/:id/cancel', params: params);
          try {
            await kit.callRoute('DELETE', '$_abJobs/:id', params: params);
          } on CtlFailure {
            // 取消还在落定：任务记录留着（已取消），不影响撤销结论。
          }
          return const OpUndoOutcome.done();
        }),
      ),
    ),
    OpDescription(
      id: 'library.audiobook.job',
      method: 'GET',
      pattern: '$_abJobs/:id',
      summary: 'One transcription job.',
      params: const <OpParam>[_jobIdParam],
    ),
    OpDescription(
      id: 'library.audiobook.job-cancel',
      method: 'POST',
      pattern: '$_abJobs/:id/cancel',
      summary: 'Cancel a transcription job. Undo retries it.',
      risk: OpRisk.write,
      params: const <OpParam>[_jobIdParam],
      undo: opCustomUndo(
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{'id': call.params['id']},
        ownedFields: const <String>{'jobState'},
        restore: ConditionalRestore((
          Map<String, Object?> payload,
          Set<String> fields,
        ) async {
          if (!fields.contains('jobState')) {
            return const OpUndoOutcome.superseded();
          }
          await kit.callRoute(
            'POST',
            '$_abJobs/:id/retry',
            params: <String, String>{'id': '${payload['id']}'},
          );
          return const OpUndoOutcome.done();
        }),
      ),
    ),
    OpDescription(
      id: 'library.audiobook.job-retry',
      method: 'POST',
      pattern: '$_abJobs/:id/retry',
      summary: 'Retry a failed / cancelled transcription job. Undo cancels it.',
      risk: OpRisk.write,
      params: const <OpParam>[_jobIdParam],
      undo: opCustomUndo(
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{'id': call.params['id']},
        ownedFields: const <String>{'jobState'},
        restore: ConditionalRestore((
          Map<String, Object?> payload,
          Set<String> fields,
        ) async {
          if (!fields.contains('jobState')) {
            return const OpUndoOutcome.superseded();
          }
          await kit.callRoute(
            'POST',
            '$_abJobs/:id/cancel',
            params: <String, String>{'id': '${payload['id']}'},
          );
          return const OpUndoOutcome.done();
        }),
      ),
    ),
    OpDescription(
      id: 'library.audiobook.job-remove',
      method: 'DELETE',
      pattern: '$_abJobs/:id',
      summary: 'Remove a finished transcription job record from the queue.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[_jobIdParam],
    ),
  ];
}

// ─────────────────────────────────────────────────────────────────────────
// 漫画 OCR
// ─────────────────────────────────────────────────────────────────────────

List<OpDescription> _describeMangaOcrOps(OpDescribeKit kit) {
  return <OpDescription>[
    OpDescription(
      id: 'library.ocr.status',
      method: 'GET',
      pattern: _ocr,
      summary:
          'Manga OCR jobs: all running / queued, or one manga (key) with its '
          'pending part count. A work locked in the app is listed as locked: '
          'true without its name; its key is a handle for library.ocr.cancel.',
      params: const <OpParam>[
        OpParam.string('key', description: 'Manga item key (book:...).'),
      ],
    ),
    OpDescription(
      id: 'library.ocr.start',
      method: 'POST',
      pattern: _ocr,
      summary:
          'Queue OCR for a manga (unrecognized volume / downloaded chapters; '
          'force re-runs the whole volume and drops cached page results). The '
          'engine may be Google Lens, which uploads pages to Google.',
      risk: OpRisk.irreversible,
      aiUses: const <OpAiUse>[OpAiUse.assist('mangaOcr')],
      ai: OpAiRuntime(
        needed: (CtlCall call, String feature) =>
            MangaAiOcrMode.fromStorageKey(
              kit.context.preferences.mangaOcrAiMode,
            ) !=
            MangaAiOcrMode.off,
      ),
      params: const <OpParam>[
        OpParam.string(
          'key',
          description: 'Manga item key (book:...).',
          required: true,
        ),
        OpParam.boolean(
          'force',
          description: 'Re-run the whole volume, discarding cached results.',
        ),
        OpParam.string(
          'engine',
          description:
              'Engine preference key for this run (default: user setting).',
        ),
        OpParam.userGate(
          'consentUpload',
          description: 'User agreed to upload pages to Google Lens.',
        ),
      ],
    ),
    OpDescription(
      id: 'library.ocr.cancel',
      method: 'POST',
      pattern: '$_ocr/cancel',
      summary: 'Cancel the OCR job of a manga (finished pages are kept).',
      risk: OpRisk.irreversible,
      params: const <OpParam>[
        OpParam.string(
          'key',
          description:
              'Manga item key (book:...), or the key of a locked row in '
              'library.ocr.status.',
          required: true,
        ),
      ],
    ),
  ];
}

// ─────────────────────────────────────────────────────────────────────────
// AI 整理库（已有撤销机制：直接挂到 organize-undo）
// ─────────────────────────────────────────────────────────────────────────

/// 同意 / 暂缓一条整理建议的撤销：调 `proposals/:id/undo`，建议回到等确认。
OpUndo _proposalUndo(OpDescribeKit kit) => opCustomUndo(
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
      <String, Object?>{'id': _map(result)['id']},
  describe: (Map<String, Object?> p) => 'organize suggestion ${p['id']}',
  ownedFields: const <String>{'proposal'},
  affectedFields: opUndoFieldsWhen(
    (Map<String, Object?> p) => p['id'] != null,
    const <String>{'proposal'},
  ),
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> ownedFields,
  ) async {
    if (!ownedFields.contains('proposal')) {
      return const OpUndoOutcome.superseded();
    }
    final Object? id = payload['id'];
    if (id == null) return const OpUndoOutcome.failed('撤销记录里没有建议 id');
    try {
      await kit.callRoute(
        'POST',
        '$_organize/proposals/:id/undo',
        params: <String, String>{'id': '$id'},
      );
    } on CtlFailure {
      return const OpUndoOutcome.superseded(
        'suggestion was already undone or the collection is gone',
      );
    }
    return const OpUndoOutcome.done();
  }),
);

List<OpDescription> _describeOrganizeOps(OpDescribeKit kit) => <OpDescription>[
  OpDescription(
    id: 'library.organize.run',
    method: 'POST',
    pattern: _organize,
    summary:
        'AI-organize one library page into collections / series tags (sends '
        'titles, authors / brands, years and video folder names to the LLM '
        'assigned to library organizing). Undo reverts the whole run.',
    risk: OpRisk.write,
    aiUses: const <OpAiUse>[
      OpAiUse.assist('libraryOrganize', when: _organizesWithAi),
    ],
    params: const <OpParam>[
      OpParam.string(
        'domain',
        description: 'Library page to organize: books, manga, video or games.',
        required: true,
        enumValues: <String>['books', 'manga', 'video', 'games'],
      ),
      OpParam.string(
        'trigger',
        description:
            'manual (default; medium-confidence moves apply) or auto (only '
            'high-confidence changes, as the background library curator).',
        enumValues: <String>['manual', 'auto'],
      ),
      OpParam.stringList(
        'entryKeys',
        description:
            'Only organize these member entries (default: the whole page).',
      ),
      OpParam.boolean(
        'rulesOnly',
        description:
            'Only the free rule-based grouping; sends nothing to the LLM.',
      ),
      OpParam.userGate(
        'yes',
        description: 'User agreed to send library metadata to the AI provider.',
      ),
    ],
    undo: opCustomUndo(
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{'runId': _map(result)['runId']},
      describe: (Map<String, Object?> p) => 'organize run ${p['runId']}',
      ownedFields: const <String>{'organizeRun'},
      affectedFields: opUndoFieldsWhen(
        (Map<String, Object?> p) => p['runId'] != null,
        const <String>{'organizeRun'},
      ),
      restore: ConditionalRestore((
        Map<String, Object?> payload,
        Set<String> ownedFields,
      ) async {
        if (!ownedFields.contains('organizeRun')) {
          return const OpUndoOutcome.superseded();
        }
        final Object? runId = payload['runId'];
        if (runId == null) return const OpUndoOutcome.failed('撤销记录里没有运行 id');
        final Object? undone = await kit.callRoute(
          'POST',
          '$_organize/runs/:id/undo',
          params: <String, String>{'id': '$runId'},
        );
        return _map(undone)['undone'] == 0
            ? const OpUndoOutcome.superseded('nothing left to undo in this run')
            : const OpUndoOutcome.done();
      }),
    ),
  ),
  const OpDescription(
    id: 'library.organize.history',
    method: 'GET',
    pattern: '$_organize/runs',
    summary: 'Past AI-organize runs with their changes and undo state.',
    params: <OpParam>[
      OpParam.integer('limit', description: 'Max runs (1-200, default 20).'),
    ],
  ),
  const OpDescription(
    id: 'library.organize.undo',
    method: 'POST',
    pattern: '$_organize/runs/:id/undo',
    summary:
        'Undo an AI-organize run (removes the collections / tags it created). '
        'Cannot be redone.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'id',
        description: 'Run id from library.organize.history.',
        required: true,
        inPath: true,
      ),
    ],
  ),
  const OpDescription(
    id: 'library.organize.proposals',
    method: 'GET',
    pattern: '$_organize/proposals',
    summary:
        'Suggestions waiting for the user: merging, renaming or removing '
        "members from the user's own collections (never applied "
        'automatically; kind merge / rename / removeMembers, removeMembers '
        'carries members and a reasonCode such as disc_extra).',
    params: <OpParam>[
      OpParam.boolean(
        'all',
        description:
            'Also list accepted / rejected / deferred / stale suggestions.',
      ),
    ],
  ),
  OpDescription(
    id: 'library.organize.proposal.accept',
    method: 'POST',
    pattern: '$_organize/proposals/:id/accept',
    summary:
        'Apply one pending suggestion as the user (merge, rename, or remove '
        "members from the user's collections). Undo puts it back and the "
        'suggestion returns to pending.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Suggestion id from library.organize.proposals.',
        required: true,
        inPath: true,
      ),
    ],
    undo: _proposalUndo(kit),
  ),
  OpDescription(
    id: 'library.organize.proposal.defer',
    method: 'POST',
    pattern: '$_organize/proposals/:id/defer',
    summary:
        'Not this time: hide one pending suggestion on this device for 7 days; '
        'it may be suggested again afterwards.',
    risk: OpRisk.write,
    undo: _proposalUndo(kit),
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Suggestion id from library.organize.proposals.',
        required: true,
        inPath: true,
      ),
    ],
  ),
  const OpDescription(
    id: 'library.organize.proposal.reject',
    method: 'POST',
    pattern: '$_organize/proposals/:id/reject',
    summary:
        'Never: reject one pending suggestion. Members it would remove or merge '
        'away are pinned to their collection (synced), so no device suggests '
        'it again.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'id',
        description: 'Suggestion id from library.organize.proposals.',
        required: true,
        inPath: true,
      ),
    ],
  ),
  const OpDescription(
    id: 'library.organize.proposal.undo',
    method: 'POST',
    pattern: '$_organize/proposals/:id/undo',
    summary:
        'Undo an accepted suggestion (put removed members back in place, '
        'split a merge, rename back) or a deferred one; the suggestion returns '
        'to pending.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'id',
        description: 'Accepted suggestion id from library.organize.proposals.',
        required: true,
        inPath: true,
      ),
    ],
  ),
];

/// 只有「按 AI」那种排法问 AI。
bool _sortsByAi(CtlCall call) => call.body['by'] == 'ai';

/// 只跑规则分组时不问 AI。
bool _organizesWithAi(CtlCall call) => call.optBool('rulesOnly') != true;
